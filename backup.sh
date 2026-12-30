#!/usr/bin/env bash
# =============================================================================
#  Pupun9 Backup Kit — универсальный бэкап в несколько хранилищ
#
#  Роли (ROLE):
#    bot      — сервер с Solo_bot: дамп PostgreSQL + конфиг/модули бота
#    web      — веб-сервер: /var/www/p9, Caddyfile, прокси, solo-brick (.env, compose)
#    support  — сервер поддержки (pupunsup): код, .env, SQLite + uploads, сертификаты
#    panel    — сервер панели Remnawave: /opt/remnawave + дамп БД из контейнера remnawave-db
#
#  Хранилища (можно включить сразу несколько — архив уйдёт во все):
#    Nextcloud (WebDAV)        NEXTCLOUD_URL / NEXTCLOUD_USER / NEXTCLOUD_APP_PASSWORD / NEXTCLOUD_DIR
#    Любой WebDAV (Я.Диск, ownCloud, HiDrive, Box…)  WEBDAV_URL / WEBDAV_USER / WEBDAV_PASSWORD / WEBDAV_DIR
#    S3-совместимые (Selectel, Timeweb, Yandex Object Storage, VK, MinIO, R2, B2, AWS)
#                              S3_ENDPOINT / S3_BUCKET / S3_ACCESS_KEY / S3_SECRET_KEY / S3_REGION / S3_PREFIX
#    SFTP                      SFTP_HOST / SFTP_USER / SFTP_PASSWORD или SFTP_KEY_FILE / SFTP_DIR
#    Telegram (бот)            TELEGRAM_BOT_TOKEN / TELEGRAM_CHAT_ID
#    Любой rclone-remote (Google Drive, Dropbox, OneDrive, Яндекс.Диск, pCloud, Mega…)
#                              RCLONE_REMOTE / RCLONE_CONFIG_FILE
#    Локально / сетевой диск  LOCAL_DIR
#
#  Шифрование (опционально): AGE_RECIPIENT — публичный ключ age (приватный ключ — НЕ на сервере!)
#  Конфиг: /etc/pupun9-backup/backup.env (см. backup.env.example), chmod 600
#  Команды: pupun9-backup [backup] | test | help
# =============================================================================
set -Eeuo pipefail

CONFIG_FILE="${PUPUN9_BACKUP_CONFIG:-/etc/pupun9-backup/backup.env}"
if [[ -f "$CONFIG_FILE" ]]; then
  set -a
  # shellcheck disable=SC1090
  . "$CONFIG_FILE"
  set +a
fi

# ---------------- значения по умолчанию ----------------
ROLE="${ROLE:-}"
KEEP_DAYS="${KEEP_DAYS:-14}"
TMP_DIR="${TMP_DIR:-/var/tmp}"
LOG_FILE="${LOG_FILE:-/var/log/pupun9-backup.log}"
LOCK_FILE="${LOCK_FILE:-/var/lock/pupun9-backup.lock}"

# bot
BOT_DIR="${BOT_DIR:-/root/Solo_bot}"
BOT_DB_NAME="${BOT_DB_NAME:-bot_bd1}"
BOT_DB_DUMP_CMD="${BOT_DB_DUMP_CMD:-}"
BOT_ITEMS="${BOT_ITEMS:-settings modules hooks panels .env}"

# web
WEB_ITEMS="${WEB_ITEMS:-/var/www/p9 /etc/caddy/Caddyfile /root/p9_htmlfix_proxy.py /root/solo-brick/.env /root/solo-brick/docker-compose.yml /root/solo-brick-ops}"

# дополнительные абсолютные пути (папки/файлы) для любой роли — кладутся в extra.tar.gz
EXTRA_PATHS="${EXTRA_PATHS:-}"

# support
SUPPORT_DIR="${SUPPORT_DIR:-/root/pupunsup}"

# panel (Remnawave)
PANEL_DIR="${PANEL_DIR:-/opt/remnawave}"
PANEL_DB_CONTAINER="${PANEL_DB_CONTAINER:-remnawave-db}"
PANEL_DB_DUMP_CMD="${PANEL_DB_DUMP_CMD:-}"

# --- хранилища ---
NEXTCLOUD_URL="${NEXTCLOUD_URL:-}"
NEXTCLOUD_USER="${NEXTCLOUD_USER:-}"
NEXTCLOUD_APP_PASSWORD="${NEXTCLOUD_APP_PASSWORD:-}"
NEXTCLOUD_DIR="${NEXTCLOUD_DIR:-Pupun9Backups}"

WEBDAV_URL="${WEBDAV_URL:-}"
WEBDAV_USER="${WEBDAV_USER:-}"
WEBDAV_PASSWORD="${WEBDAV_PASSWORD:-}"
WEBDAV_VENDOR="${WEBDAV_VENDOR:-other}"
WEBDAV_DIR="${WEBDAV_DIR:-Pupun9Backups}"

S3_ENDPOINT="${S3_ENDPOINT:-}"
S3_BUCKET="${S3_BUCKET:-}"
S3_ACCESS_KEY="${S3_ACCESS_KEY:-}"
S3_SECRET_KEY="${S3_SECRET_KEY:-}"
S3_REGION="${S3_REGION:-us-east-1}"
S3_PREFIX="${S3_PREFIX:-Pupun9Backups}"
S3_PROVIDER="${S3_PROVIDER:-Other}"
S3_ACL="${S3_ACL:-private}"
S3_FORCE_PATH_STYLE="${S3_FORCE_PATH_STYLE:-}"

SFTP_HOST="${SFTP_HOST:-}"
SFTP_PORT="${SFTP_PORT:-22}"
SFTP_USER="${SFTP_USER:-}"
SFTP_PASSWORD="${SFTP_PASSWORD:-}"
SFTP_KEY_FILE="${SFTP_KEY_FILE:-}"
SFTP_DIR="${SFTP_DIR:-/backups/Pupun9Backups}"

RCLONE_REMOTE="${RCLONE_REMOTE:-}"
RCLONE_CONFIG_FILE="${RCLONE_CONFIG_FILE:-}"

TELEGRAM_BOT_TOKEN="${TELEGRAM_BOT_TOKEN:-}"
TELEGRAM_CHAT_ID="${TELEGRAM_CHAT_ID:-}"
TELEGRAM_API_BASE="${TELEGRAM_API_BASE:-https://api.telegram.org}"
TELEGRAM_MAX_MB="${TELEGRAM_MAX_MB:-45}"

LOCAL_DIR="${LOCAL_DIR:-}"

# --- шифрование ---
AGE_RECIPIENT="${AGE_RECIPIENT:-}"

# --- уведомления (необязательно) ---
NOTIFY_TG_BOT_TOKEN="${NOTIFY_TG_BOT_TOKEN:-${TELEGRAM_BOT_TOKEN:-}}"
NOTIFY_TG_CHAT_ID="${NOTIFY_TG_CHAT_ID:-${TELEGRAM_CHAT_ID:-}}"
NOTIFY_ON_SUCCESS="${NOTIFY_ON_SUCCESS:-0}"

# ---------------- служебное ----------------
# Без аргументов: в интерактивном терминале — меню, в systemd/cron (без TTY) — бэкап.
if [[ $# -eq 0 ]]; then
  if [[ -t 0 && -t 1 ]]; then CMD="menu"; else CMD="backup"; fi
else
  CMD="$1"
fi
TS="$(date +%Y%m%d-%H%M%S)"
HOSTTAG="$(hostname -s 2>/dev/null | tr -cd 'A-Za-z0-9._-')"
HOSTTAG="${HOSTTAG:-host}"
ROLE="${ROLE:-}"

mkdir -p "$(dirname "$LOG_FILE")" "$(dirname "$LOCK_FILE")" "$TMP_DIR" 2>/dev/null || true

log() {
  local line
  line="$(date '+%Y-%m-%d %H:%M:%S') [$ROLE@$HOSTTAG] $*"
  printf '%s\n' "$line" >>"$LOG_FILE" 2>/dev/null || true
  printf '%s\n' "$line"
}

tg_notify() {
  [[ -n "$NOTIFY_TG_BOT_TOKEN" && -n "$NOTIFY_TG_CHAT_ID" ]] || return 0
  curl -fsS --max-time 15 \
    "${TELEGRAM_API_BASE%/}/bot${NOTIFY_TG_BOT_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${NOTIFY_TG_CHAT_ID}" \
    --data-urlencode "text=$1" >/dev/null 2>&1 || true
}

die() {
  log "ОШИБКА: $*"
  tg_notify "❌ Бэкап ($ROLE@$HOSTTAG) не удался: $*"
  exit 1
}

usage() {
  cat <<'EOF'
Pupun9 Backup Kit

Использование:
  pupun9-backup            — интерактивное меню (в терминале); в cron/systemd — сразу бэкап
  pupun9-backup menu       — открыть меню
  pupun9-backup backup     — собрать архив и отправить во все настроенные хранилища
  pupun9-backup test       — проверить доступность всех настроенных хранилищ (без архива)
  pupun9-backup help       — эта справка

Конфиг: /etc/pupun9-backup/backup.env (chmod 600), пример — backup.env.example
Роль (ROLE) и хотя бы одно хранилище должны быть настроены.
EOF
}

show_settings() {
  echo "Конфиг: $CONFIG_FILE"
  [[ -f "$CONFIG_FILE" ]] || { echo "  (файла нет)"; return 0; }
  local line k v
  while IFS= read -r line; do
    [[ "$line" =~ ^([A-Z0-9_]+)=(.*)$ ]] || continue
    k="${BASH_REMATCH[1]}"
    v="${BASH_REMATCH[2]}"
    [[ -z "$v" ]] && continue
    if [[ "$k" =~ (PASSWORD|SECRET|TOKEN|KEY) ]]; then v="***"; fi
    printf '  %s=%s\n' "$k" "$v"
  done <"$CONFIG_FILE"
}

show_restore_hint() {
  case "${ROLE:-}" in
    bot)
      cat <<'TXT'
Восстановление bot (API-сервер):
  mkdir -p /tmp/restore && tar -xzf bot-<host>-<ts>.tar.gz -C /tmp/restore
  su - postgres -c "pg_restore --clean --if-exists --no-owner -d bot_bd1 /tmp/restore/db.dump"
  tar -xzf /tmp/restore/files.tar.gz -C /root/Solo_bot
  systemctl restart bot.service
TXT
      ;;
    web)
      cat <<'TXT'
Восстановление web (веб-сервер):
  tmp=$(mktemp -d) && tar -xzf web-<host>-<ts>.tar.gz -C "$tmp"
  cp -a "$tmp/var/www/p9/." /var/www/p9/
  cp -a "$tmp/etc/caddy/Caddyfile" /etc/caddy/Caddyfile
  caddy validate --config /etc/caddy/Caddyfile && systemctl reload caddy
TXT
      ;;
    support)
      cat <<'TXT'
Восстановление support (сервер поддержки):
  systemctl stop pupunsup
  tar -xzf support-<host>-<ts>.tar.gz -C /root/pupunsup
  systemctl start pupunsup
  curl -sk https://127.0.0.1:8443/health
TXT
      ;;
    panel)
      cat <<'TXT'
Восстановление panel (Remnawave):
  mkdir -p /tmp/restore && tar -xzf panel-<host>-<ts>.tar.gz -C /tmp/restore
  docker exec -i remnawave-db sh -c 'pg_restore --clean --if-exists --no-owner -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < /tmp/restore/db.dump
  tar -xzf /tmp/restore/files.tar.gz -C /opt/remnawave
  cd /opt/remnawave && docker compose up -d
TXT
      ;;
    *) echo "ROLE не задана — сначала настройте $CONFIG_FILE" ;;
  esac
  echo "(если архив .age: age -d -i age-key.txt <файл>.age | tar -xzf - -C /tmp/restore)"
  echo "(если внутри архива есть extra.tar.gz: tar -xzf extra.tar.gz -C /)"
}

# ---------------- мастер настройки (редактирует backup.env) ----------------
cfg_get() { # key -> значение из файла конфига (или пусто)
  local key="$1"
  ( set -a; . "$CONFIG_FILE" >/dev/null 2>&1 || true; set +a; printf '%s' "${!key-}" )
}

cfg_set() { # key value — обновляет/добавляет/удаляет (пустое value = удалить ключ)
  local key="$1" val="${2-}" esc tmp
  mkdir -p "$(dirname "$CONFIG_FILE")"
  tmp="${CONFIG_FILE}.tmp.$$"
  if [[ -f "$CONFIG_FILE" ]]; then
    grep -vE "^${key}=" "$CONFIG_FILE" >"$tmp" || true
  else
    : >"$tmp"
  fi
  if [[ -n "$val" ]]; then
    esc="${val//\\/\\\\}"
    esc="${esc//\"/\\\"}"
    esc="${esc//\$/\\\$}"
    esc="${esc//\`/\\\`}"
    printf '%s="%s"\n' "$key" "$esc" >>"$tmp"
  fi
  chmod 600 "$tmp"
  mv -f "$tmp" "$CONFIG_FILE"
}

ask() { # label current [secret] -> новое значение (Enter=оставить, "-"=очистить)
  local label="$1" cur="${2-}" secret="${3-}" ans disp
  if [[ -n "$secret" && -n "$cur" ]]; then disp="*** (задано)"; else disp="${cur:-пусто}"; fi
  if [[ -n "$secret" ]]; then
    printf '  %s [%s]: ' "$label" "$disp" >&2
    IFS= read -rs ans || return 1
    printf '\n' >&2
  else
    printf '  %s [%s]: ' "$label" "$disp" >&2
    IFS= read -r ans || return 1
  fi
  if [[ -z "$ans" ]]; then printf '%s' "$cur"; return 0; fi
  if [[ "$ans" == "-" ]]; then printf ''; return 0; fi
  printf '%s' "$ans"
}

wiz_onoff() { if [[ -n "$(cfg_get "$1")" ]]; then echo "настроено"; else echo "нет"; fi; }

wizard_role() {
  local cur c r
  cur="$(cfg_get ROLE)"
  echo "  Роли:"
  echo "   1) bot     — API-сервер с Solo_bot (PostgreSQL + файлы бота)"
  echo "   2) web     — веб-сервер (сайт, Caddy, solo-brick)"
  echo "   3) support — сервер поддержки (pupunsup + SQLite)"
  echo "   4) panel   — сервер панели Remnawave (/opt/remnawave + БД в docker)"
  read -r -p "  Роль [${cur:-не задана}] (1-4 / Enter): " c || return 0
  case "$c" in
    1|bot) r="bot" ;;
    2|web) r="web" ;;
    3|support) r="support" ;;
    4|panel) r="panel" ;;
    "") return 0 ;;
    *) echo "  Не понял: $c"; return 0 ;;
  esac
  cfg_set ROLE "$r"
  echo "  ✓ ROLE=$r"
}

wizard_keep_days() {
  local cur v
  cur="$(cfg_get KEEP_DAYS)"; cur="${cur:-14}"
  v="$(ask "Сколько дней хранить архивы (KEEP_DAYS, 0 = не удалять)" "$cur")" || return 0
  [[ -z "$v" ]] && v="14"
  if [[ ! "$v" =~ ^[0-9]+$ ]]; then echo "  Нужно число, оставил как было"; return 0; fi
  cfg_set KEEP_DAYS "$v"
  echo "  ✓ KEEP_DAYS=$v"
}

wizard_items() {
  local role v cur
  role="$(cfg_get ROLE)"
  case "$role" in
    bot)
      echo "  Что бэкапить (роль bot):"
      v="$(ask "Каталог Solo_bot (BOT_DIR)" "$(cfg_get BOT_DIR || true)")" || return 0
      [[ -z "$v" ]] && v="/root/Solo_bot"; cfg_set BOT_DIR "$v"
      v="$(ask "Имя БД PostgreSQL (BOT_DB_NAME)" "$(cfg_get BOT_DB_NAME || true)")" || return 0
      [[ -z "$v" ]] && v="bot_bd1"; cfg_set BOT_DB_NAME "$v"
      cur="$(cfg_get BOT_ITEMS)"; cur="${cur:-settings modules hooks panels .env}"
      v="$(ask "Что взять из каталога бота (BOT_ITEMS, через пробел; можно дописать свои папки)" "$cur")" || return 0
      [[ -z "$v" ]] && v="settings modules hooks panels .env"; cfg_set BOT_ITEMS "$v"
      v="$(ask "Своя команда дампа БД (BOT_DB_DUMP_CMD, Enter — по умолчанию)" "$(cfg_get BOT_DB_DUMP_CMD)")" || return 0
      cfg_set BOT_DB_DUMP_CMD "$v"
      v="$(ask "Доп. абсолютные пути через пробел (EXTRA_PATHS, напр. /etc/nginx /var/log/myapp)" "$(cfg_get EXTRA_PATHS)")" || return 0
      cfg_set EXTRA_PATHS "$v"
      echo "  ✓ Сохранено"
      ;;
    web)
      echo "  Что бэкапить (роль web) — можно указать свои папки/файлы через пробел:"
      cur="$(cfg_get WEB_ITEMS)"; cur="${cur:-/var/www/p9 /etc/caddy/Caddyfile /root/p9_htmlfix_proxy.py /root/solo-brick/.env /root/solo-brick/docker-compose.yml /root/solo-brick-ops}"
      v="$(ask "Список путей (WEB_ITEMS) — через пробел, можно дописывать свои папки/файлы" "$cur")" || return 0
      [[ -z "$v" ]] && return 0
      cfg_set WEB_ITEMS "$v"
      echo "  ✓ Сохранено"
      ;;
    support)
      echo "  Что бэкапить (роль support):"
      v="$(ask "Каталог сервиса поддержки (SUPPORT_DIR)" "$(cfg_get SUPPORT_DIR || true)")" || return 0
      [[ -z "$v" ]] && v="/root/pupunsup"; cfg_set SUPPORT_DIR "$v"
      v="$(ask "Доп. абсолютные пути через пробел (EXTRA_PATHS, Enter — не нужно)" "$(cfg_get EXTRA_PATHS)")" || return 0
      cfg_set EXTRA_PATHS "$v"
      echo "  ✓ Сохранено"
      ;;
    panel)
      echo "  Что бэкапить (роль panel):"
      v="$(ask "Каталог панели Remnawave (PANEL_DIR)" "$(cfg_get PANEL_DIR || true)")" || return 0
      [[ -z "$v" ]] && v="/opt/remnawave"; cfg_set PANEL_DIR "$v"
      v="$(ask "Имя docker-контейнера с БД (PANEL_DB_CONTAINER)" "$(cfg_get PANEL_DB_CONTAINER || true)")" || return 0
      [[ -z "$v" ]] && v="remnawave-db"; cfg_set PANEL_DB_CONTAINER "$v"
      v="$(ask "Доп. абсолютные пути через пробел (EXTRA_PATHS, Enter — не нужно)" "$(cfg_get EXTRA_PATHS)")" || return 0
      cfg_set EXTRA_PATHS "$v"
      echo "  ✓ Сохранено"
      ;;
    *) echo "  Сначала выберите роль сервера (пункт 1)." ;;
  esac
}

wizard_nextcloud() {
  local url user pass dir
  echo "  Nextcloud (Enter — оставить, '-' — отключить/очистить):"
  url="$(ask "Адрес (https://cloud.example.com)" "$(cfg_get NEXTCLOUD_URL)")" || return 0
  cfg_set NEXTCLOUD_URL "$url"
  if [[ -z "$url" ]]; then
    cfg_set NEXTCLOUD_USER ""; cfg_set NEXTCLOUD_APP_PASSWORD ""; echo "  Nextcloud отключён"; return 0
  fi
  user="$(ask "Логин" "$(cfg_get NEXTCLOUD_USER)")" || return 0
  cfg_set NEXTCLOUD_USER "$user"
  pass="$(ask "Пароль приложения (ввод не виден)" "$(cfg_get NEXTCLOUD_APP_PASSWORD)" secret)" || return 0
  cfg_set NEXTCLOUD_APP_PASSWORD "$pass"
  dir="$(ask "Папка в облаке" "$(cfg_get NEXTCLOUD_DIR || true)")" || return 0
  [[ -z "$dir" ]] && dir="Pupun9Backups"
  cfg_set NEXTCLOUD_DIR "$dir"
  echo "  ✓ Nextcloud сохранён: ${url%/} → ${dir%/}/$(cfg_get ROLE)"
}

wizard_webdav() {
  local url user pass vendor dir
  echo "  WebDAV (Яндекс.Диск: https://webdav.yandex.ru, логин + пароль приложения):"
  url="$(ask "URL WebDAV" "$(cfg_get WEBDAV_URL)")" || return 0
  cfg_set WEBDAV_URL "$url"
  if [[ -z "$url" ]]; then
    cfg_set WEBDAV_USER ""; cfg_set WEBDAV_PASSWORD ""; echo "  WebDAV отключён"; return 0
  fi
  user="$(ask "Логин" "$(cfg_get WEBDAV_USER)")" || return 0
  cfg_set WEBDAV_USER "$user"
  pass="$(ask "Пароль приложения (ввод не виден)" "$(cfg_get WEBDAV_PASSWORD)" secret)" || return 0
  cfg_set WEBDAV_PASSWORD "$pass"
  vendor="$(ask "Тип WebDAV (nextcloud / owncloud / other)" "$(cfg_get WEBDAV_VENDOR || true)")" || return 0
  [[ -z "$vendor" ]] && vendor="other"
  cfg_set WEBDAV_VENDOR "$vendor"
  dir="$(ask "Папка" "$(cfg_get WEBDAV_DIR || true)")" || return 0
  [[ -z "$dir" ]] && dir="Pupun9Backups"
  cfg_set WEBDAV_DIR "$dir"
  echo "  ✓ WebDAV сохранён: ${url%/} → ${dir%/}/$(cfg_get ROLE)"
}

wizard_s3() {
  local v
  echo "  S3-совместимое хранилище (Selectel, Timeweb, Yandex Object Storage, MinIO, R2, B2, AWS…):"
  v="$(ask "Endpoint (например https://s3.twcstorage.ru; для AWS можно пусто)" "$(cfg_get S3_ENDPOINT)")" || return 0
  local bucket
  bucket="$(ask "Бакет (bucket; '-' — отключить S3)" "$(cfg_get S3_BUCKET)")" || return 0
  if [[ -z "$bucket" ]]; then
    cfg_set S3_BUCKET ""; cfg_set S3_ENDPOINT ""; cfg_set S3_ACCESS_KEY ""; cfg_set S3_SECRET_KEY ""; echo "  S3 отключён"; return 0
  fi
  cfg_set S3_ENDPOINT "$v"
  cfg_set S3_BUCKET "$bucket"
  v="$(ask "Access key" "$(cfg_get S3_ACCESS_KEY)")" || return 0; cfg_set S3_ACCESS_KEY "$v"
  v="$(ask "Secret key (ввод не виден)" "$(cfg_get S3_SECRET_KEY)" secret)" || return 0; cfg_set S3_SECRET_KEY "$v"
  v="$(ask "Регион (S3_REGION)" "$(cfg_get S3_REGION || true)")" || return 0; [[ -z "$v" ]] && v="us-east-1"; cfg_set S3_REGION "$v"
  v="$(ask "Provider rclone (Other / AWS / Minio / Cloudflare…)" "$(cfg_get S3_PROVIDER || true)")" || return 0; [[ -z "$v" ]] && v="Other"; cfg_set S3_PROVIDER "$v"
  v="$(ask "Префикс/папка в бакете (S3_PREFIX)" "$(cfg_get S3_PREFIX || true)")" || return 0; [[ -z "$v" ]] && v="Pupun9Backups"; cfg_set S3_PREFIX "$v"
  v="$(ask "force_path_style (true для MinIO; Enter — нет)" "$(cfg_get S3_FORCE_PATH_STYLE)")" || return 0; cfg_set S3_FORCE_PATH_STYLE "$v"
  echo "  ✓ S3 сохранён: ${bucket}/$(cfg_get S3_PREFIX || true)/$(cfg_get ROLE)"
}

wizard_sftp() {
  local v
  echo "  SFTP:"
  v="$(ask "Хост (SFTP_HOST)" "$(cfg_get SFTP_HOST)")" || return 0
  cfg_set SFTP_HOST "$v"
  if [[ -z "$v" ]]; then
    cfg_set SFTP_USER ""; cfg_set SFTP_PASSWORD ""; cfg_set SFTP_KEY_FILE ""; echo "  SFTP отключён"; return 0
  fi
  v="$(ask "Порт" "$(cfg_get SFTP_PORT || true)")" || return 0; [[ -z "$v" ]] && v="22"; cfg_set SFTP_PORT "$v"
  v="$(ask "Пользователь" "$(cfg_get SFTP_USER)")" || return 0; cfg_set SFTP_USER "$v"
  v="$(ask "Пароль (ввод не виден)" "$(cfg_get SFTP_PASSWORD)" secret)" || return 0; cfg_set SFTP_PASSWORD "$v"
  v="$(ask "Или путь к приватному ключу (SFTP_KEY_FILE)" "$(cfg_get SFTP_KEY_FILE)")" || return 0; cfg_set SFTP_KEY_FILE "$v"
  v="$(ask "Папка (SFTP_DIR)" "$(cfg_get SFTP_DIR || true)")" || return 0; [[ -z "$v" ]] && v="/backups/Pupun9Backups"; cfg_set SFTP_DIR "$v"
  echo "  ✓ SFTP сохранён: $(cfg_get SFTP_USER)@$(cfg_get SFTP_HOST):$(cfg_get SFTP_DIR)/$(cfg_get ROLE)"
}

wizard_telegram() {
  local v
  echo "  Telegram (бот шлёт архив документом в чат/группу):"
  v="$(ask "Токен бота (TELEGRAM_BOT_TOKEN; '-' — отключить)" "$(cfg_get TELEGRAM_BOT_TOKEN)" secret)" || return 0
  cfg_set TELEGRAM_BOT_TOKEN "$v"
  if [[ -z "$v" ]]; then
    cfg_set TELEGRAM_CHAT_ID ""; echo "  Telegram отключён"; return 0
  fi
  v="$(ask "Chat ID (например -1001234567890)" "$(cfg_get TELEGRAM_CHAT_ID)")" || return 0
  cfg_set TELEGRAM_CHAT_ID "$v"
  if [[ -z "$(cfg_get TELEGRAM_CHAT_ID)" ]]; then echo "  Telegram отключён"; return 0; fi
  v="$(ask "API base" "$(cfg_get TELEGRAM_API_BASE || true)")" || return 0; [[ -z "$v" ]] && v="https://api.telegram.org"; cfg_set TELEGRAM_API_BASE "$v"
  v="$(ask "Макс. размер части, МБ (больше — режется на части)" "$(cfg_get TELEGRAM_MAX_MB || true)")" || return 0; [[ -z "$v" ]] && v="45"; cfg_set TELEGRAM_MAX_MB "$v"
  echo "  ✓ Telegram сохранён"
}

wizard_rclone() {
  local v
  echo "  Любой rclone-remote (Google Drive, Dropbox, OneDrive, Яндекс.Диск, pCloud, Mega…)."
  echo "  Сначала один раз настройте remote: rclone config"
  v="$(ask "Remote (remote:path, напр. gdrive:Pupun9Backups; '-' — отключить)" "$(cfg_get RCLONE_REMOTE)")" || return 0
  cfg_set RCLONE_REMOTE "$v"
  if [[ -z "$v" ]]; then echo "  rclone-remote отключён"; return 0; fi
  v="$(ask "Путь к своему rclone.conf (Enter — стандартный)" "$(cfg_get RCLONE_CONFIG_FILE)")" || return 0
  cfg_set RCLONE_CONFIG_FILE "$v"
  echo "  ✓ rclone-remote сохранён: $v/${ROLE}"
}

wizard_local() {
  local v
  echo "  Локальная / сетевая папка (NAS, SMB/NFS, rclone mount):"
  v="$(ask "Папка (LOCAL_DIR; '-' — отключить)" "$(cfg_get LOCAL_DIR)")" || return 0
  cfg_set LOCAL_DIR "$v"
  if [[ -n "$v" ]]; then echo "  ✓ Локально сохранено: ${v%/}/$(cfg_get ROLE)"; else echo "  Локальная папка отключена"; fi
}

wizard_age() {
  local v
  echo "  Шифрование архивов (age). Приватный ключ храните НЕ на сервере!"
  echo "  Создать ключ: age-keygen -o age-key.txt  →  в выводе будет Public key: age1..."
  v="$(ask "Публичный ключ AGE_RECIPIENT (Enter — оставить, '-' — выключить)" "$(cfg_get AGE_RECIPIENT)")" || return 0
  cfg_set AGE_RECIPIENT "$v"
  if [[ -n "$v" ]]; then echo "  ✓ Шифрование включено"; else echo "  Шифрование выключено"; fi
}

wizard_settings() {
  local c
  while true; do
    printf '\n===== Мастер настройки =====\n'
    printf 'Файл: %s\n' "$CONFIG_FILE"
    printf 'Роль: %s | Срок хранения: %s дн.\n' "$(cfg_get ROLE)" "$(cfg_get KEEP_DAYS || true)"
    printf 'Хранилища: Nextcloud=%s | WebDAV=%s | S3=%s | SFTP=%s | Telegram=%s | rclone=%s | Локально=%s | age=%s\n' \
      "$(wiz_onoff NEXTCLOUD_URL)" "$(wiz_onoff WEBDAV_URL)" "$(wiz_onoff S3_BUCKET)" "$(wiz_onoff SFTP_HOST)" \
      "$(wiz_onoff TELEGRAM_BOT_TOKEN)" "$(wiz_onoff RCLONE_REMOTE)" "$(wiz_onoff LOCAL_DIR)" "$(wiz_onoff AGE_RECIPIENT)"
    printf '  1) Роль сервера (bot / web / support / panel)\n'
    printf '  2) Срок хранения (KEEP_DAYS)\n'
    printf '  3) Что бэкапить — свои папки/файлы\n'
    printf '  4) Nextcloud  [%s]\n' "$(wiz_onoff NEXTCLOUD_URL)"
    printf '  5) WebDAV (Яндекс.Диск и др.)  [%s]\n' "$(wiz_onoff WEBDAV_URL)"
    printf '  6) S3-хранилище  [%s]\n' "$(wiz_onoff S3_BUCKET)"
    printf '  7) SFTP  [%s]\n' "$(wiz_onoff SFTP_HOST)"
    printf '  8) Telegram  [%s]\n' "$(wiz_onoff TELEGRAM_BOT_TOKEN)"
    printf '  9) rclone-remote (Google Drive / Dropbox / …)  [%s]\n' "$(wiz_onoff RCLONE_REMOTE)"
    printf ' 10) Локальная / сетевая папка  [%s]\n' "$(wiz_onoff LOCAL_DIR)"
    printf ' 11) Шифрование age  [%s]\n' "$(wiz_onoff AGE_RECIPIENT)"
    printf ' 12) Проверить хранилища (test)\n'
    printf '  0) Назад (всё сохраняется сразу)\n'
    read -r -p 'Выбор: ' c || return 0
    case "$c" in
      1) wizard_role ;;
      2) wizard_keep_days ;;
      3) wizard_items ;;
      4) wizard_nextcloud ;;
      5) wizard_webdav ;;
      6) wizard_s3 ;;
      7) wizard_sftp ;;
      8) wizard_telegram ;;
      9) wizard_rclone ;;
      10) wizard_local ;;
      11) wizard_age ;;
      12) bash "$0" test || true ;;
      0|q|Q) return 0 ;;
      *) echo "  Нет такого пункта: $c" ;;
    esac
  done
}

main_menu() {
  local c
  while true; do
    printf '\n========== Pupun9 Backup (%s@%s) ==========\n' "${ROLE:-?}" "$HOSTTAG"
    printf '  1) Сделать бэкап сейчас\n'
    printf '  2) Проверить хранилища\n'
    printf '  3) Последние логи\n'
    printf '  4) Расписание (таймер)\n'
    printf '  5) Настройки (секреты скрыты)\n'
    printf '  6) Мастер настройки: хранилища, папки, срок хранения\n'
    printf '  7) Как восстановить из бэкапа\n'
    printf '  0) Выход\n'
    read -r -p 'Выбор: ' c || return 0
    case "$c" in
      1) bash "$0" backup || true ;;
      2) bash "$0" test || true ;;
      3) if [[ -f "$LOG_FILE" ]]; then tail -n 30 "$LOG_FILE"; else echo "Лога пока нет: $LOG_FILE"; fi ;;
      4)
        if command -v systemctl >/dev/null 2>&1; then
          systemctl list-timers pupun9-backup.timer --no-pager 2>/dev/null | sed -n '1,3p' || true
          systemctl status pupun9-backup.timer --no-pager -n 0 2>/dev/null | sed -n '1,6p' || true
        else
          echo "systemd не найден (возможно, используется cron)"
        fi
        ;;
      5) show_settings ;;
      6) wizard_settings ;;
      7) show_restore_hint ;;
      0|q|Q) return 0 ;;
      *) echo "Нет такого пункта: $c" ;;
    esac
  done
}

case "$CMD" in
  backup|test) ;;
  menu) main_menu; exit 0 ;;
  help|-h|--help) usage; exit 0 ;;
  *) echo "Неизвестная команда: $CMD (см. pupun9-backup help)" >&2; exit 1 ;;
esac

# один экземпляр за раз
exec 9>"$LOCK_FILE"
flock -n 9 || { log "уже выполняется другой экземпляр — выходим"; exit 0; }

STAGE="$(mktemp -d "${TMP_DIR%/}/pupun9-backup.XXXXXX")"
RC_FILE="$(mktemp "${TMP_DIR%/}/pupun9-rclone.XXXXXX")"
chmod 600 "$RC_FILE"
cleanup() {
  rm -rf "$STAGE" 2>/dev/null || true
  rm -f "$RC_FILE" 2>/dev/null || true
}
trap cleanup EXIT

# ---------------- проверка конфигурации ----------------
case "$ROLE" in
  bot|web|support|panel) ;;
  *) die "ROLE должна быть bot, web, support или panel (сейчас: '${ROLE}')" ;;
esac

HAS_NC=0; HAS_WEBDAV=0; HAS_S3=0; HAS_SFTP=0; HAS_RCLONE=0; HAS_TG=0; HAS_LOCAL=0

[[ -n "$NEXTCLOUD_URL" ]] && HAS_NC=1
[[ -n "$WEBDAV_URL" ]] && HAS_WEBDAV=1
[[ -n "$S3_BUCKET" ]] && HAS_S3=1
[[ -n "$SFTP_HOST" ]] && HAS_SFTP=1
[[ -n "$RCLONE_REMOTE" ]] && HAS_RCLONE=1
[[ -n "$TELEGRAM_BOT_TOKEN" && -n "$TELEGRAM_CHAT_ID" ]] && HAS_TG=1
[[ -n "$LOCAL_DIR" ]] && HAS_LOCAL=1

if (( HAS_NC )); then
  [[ -n "$NEXTCLOUD_USER" ]] || die "Nextcloud: не задан NEXTCLOUD_USER"
  [[ -n "$NEXTCLOUD_APP_PASSWORD" ]] || die "Nextcloud: не задан NEXTCLOUD_APP_PASSWORD (пароль приложения)"
fi
if (( HAS_WEBDAV )); then
  [[ -n "$WEBDAV_USER" ]] || die "WebDAV: не задан WEBDAV_USER"
  [[ -n "$WEBDAV_PASSWORD" ]] || die "WebDAV: не задан WEBDAV_PASSWORD (пароль приложения/токен)"
fi
if (( HAS_S3 )); then
  [[ -n "$S3_ACCESS_KEY" ]] || die "S3: не задан S3_ACCESS_KEY"
  [[ -n "$S3_SECRET_KEY" ]] || die "S3: не задан S3_SECRET_KEY"
fi
if (( HAS_SFTP )); then
  [[ -n "$SFTP_USER" ]] || die "SFTP: не задан SFTP_USER"
  [[ -n "$SFTP_PASSWORD" || -n "$SFTP_KEY_FILE" ]] || die "SFTP: нужен SFTP_PASSWORD или SFTP_KEY_FILE"
  if [[ -n "$SFTP_KEY_FILE" && ! -f "$SFTP_KEY_FILE" ]]; then
    die "SFTP: ключ не найден: $SFTP_KEY_FILE"
  fi
fi
if (( HAS_RCLONE )); then
  [[ "$RCLONE_REMOTE" == *:* ]] || die "RCLONE_REMOTE должен быть вида remote:path (например gdrive:Pupun9Backups)"
  if [[ -n "$RCLONE_CONFIG_FILE" && ! -f "$RCLONE_CONFIG_FILE" ]]; then
    die "RCLONE_CONFIG_FILE не найден: $RCLONE_CONFIG_FILE"
  fi
fi
if (( HAS_TG )); then
  [[ "$TELEGRAM_MAX_MB" =~ ^[0-9]+$ && "$TELEGRAM_MAX_MB" -gt 0 ]] || die "TELEGRAM_MAX_MB должен быть числом > 0"
fi
if (( HAS_NC || HAS_WEBDAV || HAS_S3 || HAS_SFTP || HAS_RCLONE )); then
  command -v rclone >/dev/null 2>&1 || die "rclone не установлен (apt-get install -y rclone или https://rclone.org/install/)"
fi

DEST_COUNT=$((HAS_NC + HAS_WEBDAV + HAS_S3 + HAS_SFTP + HAS_RCLONE + HAS_TG + HAS_LOCAL))
(( DEST_COUNT > 0 )) || die "не настроено ни одного хранилища (Nextcloud/WebDAV/S3/SFTP/rclone/Telegram/LOCAL_DIR)"

# ---------------- сборка временного конфига rclone ----------------
build_rclone_config() {
  : >"$RC_FILE"
  local obscured

  if (( HAS_NC )); then
    obscured="$(rclone obscure "$NEXTCLOUD_APP_PASSWORD")" || die "rclone obscure не сработал"
    {
      printf '[nc]\n'
      printf 'type = webdav\n'
      printf 'url = %s\n' "${NEXTCLOUD_URL%/}/remote.php/dav/files/${NEXTCLOUD_USER}/"
      printf 'vendor = nextcloud\n'
      printf 'user = %s\n' "$NEXTCLOUD_USER"
      printf 'pass = %s\n' "$obscured"
    } >>"$RC_FILE"
  fi

  if (( HAS_WEBDAV )); then
    obscured="$(rclone obscure "$WEBDAV_PASSWORD")" || die "rclone obscure не сработал"
    {
      printf '[dav]\n'
      printf 'type = webdav\n'
      printf 'url = %s\n' "${WEBDAV_URL%/}/"
      printf 'vendor = %s\n' "$WEBDAV_VENDOR"
      printf 'user = %s\n' "$WEBDAV_USER"
      printf 'pass = %s\n' "$obscured"
    } >>"$RC_FILE"
  fi

  if (( HAS_S3 )); then
    obscured="$(rclone obscure "$S3_SECRET_KEY")" || die "rclone obscure не сработал"
    {
      printf '[s3]\n'
      printf 'type = s3\n'
      printf 'provider = %s\n' "$S3_PROVIDER"
      printf 'access_key_id = %s\n' "$S3_ACCESS_KEY"
      printf 'secret_access_key = %s\n' "$obscured"
      [[ -n "$S3_ENDPOINT" ]] && printf 'endpoint = %s\n' "$S3_ENDPOINT"
      printf 'region = %s\n' "$S3_REGION"
      printf 'acl = %s\n' "$S3_ACL"
      if [[ -n "$S3_FORCE_PATH_STYLE" ]]; then
        printf 'force_path_style = %s\n' "$S3_FORCE_PATH_STYLE"
      fi
    } >>"$RC_FILE"
  fi

  if (( HAS_SFTP )); then
    {
      printf '[sftp]\n'
      printf 'type = sftp\n'
      printf 'host = %s\n' "$SFTP_HOST"
      printf 'user = %s\n' "$SFTP_USER"
      printf 'port = %s\n' "$SFTP_PORT"
      if [[ -n "$SFTP_KEY_FILE" ]]; then
        printf 'key_file = %s\n' "$SFTP_KEY_FILE"
      fi
      if [[ -n "$SFTP_PASSWORD" ]]; then
        obscured="$(rclone obscure "$SFTP_PASSWORD")" || die "rclone obscure не сработал"
        printf 'pass = %s\n' "$obscured"
      fi
    } >>"$RC_FILE"
  fi
}

build_rclone_config

# ---------------- универсальная загрузка через rclone ----------------
# Nextcloud/WebDAV может показывать только что загруженный файл в листинге
# с небольшой задержкой, поэтому проверяем наличие с несколькими попытками.
rclone_wait_file() { # cfg remote name
  local cfg="$1" remote="$2" name="$3" i listing
  local -a R=(rclone)
  [[ -n "$cfg" ]] && R+=(--config "$cfg")
  for i in 1 2 3 4 5; do
    listing="$("${R[@]}" lsf --files-only "$remote" 2>/dev/null || true)"
    # без пайпа в grep -q: при pipefail SIGPIPE от lsf ломал проверку
    if grep -Fxq -- "$name" <<<"$listing"; then
      return 0
    fi
    sleep 1
  done
  return 1
}

rclone_upload() { # $1 = путь к rclone-конфигу ("" — дефолтный), $2 = remote base (remote:path)
  local cfg="$1" base="$2"
  local remote="${base%/}/${ROLE}"
  local -a R=(rclone)
  [[ -n "$cfg" ]] && R+=(--config "$cfg")

  "${R[@]}" mkdir "$remote" >/dev/null 2>&1 || true
  "${R[@]}" copyto "$ARCHIVE" "$remote/$ARCHIVE_NAME" >/dev/null \
    || { log "    rclone copyto: ошибка загрузки"; return 1; }
  if ! rclone_wait_file "$cfg" "$remote" "$ARCHIVE_NAME"; then
    log "    файл после загрузки не найден в $remote"
    return 1
  fi
  if [[ "$KEEP_DAYS" =~ ^[0-9]+$ && "$KEEP_DAYS" -gt 0 ]]; then
    "${R[@]}" delete --min-age "${KEEP_DAYS}d" --include "${ROLE}-*.tar.gz*" "$remote" >/dev/null 2>&1 \
      || log "    предупреждение: ротация в $remote не удалась (не критично)"
  fi
  return 0
}

rclone_probe() { # проверка записи/чтения/удаления маленького файла
  local cfg="$1" base="$2"
  local remote="${base%/}/${ROLE}"
  local -a R=(rclone)
  [[ -n "$cfg" ]] && R+=(--config "$cfg")
  local probe_name=".pupun9-test-$$"
  local probe="$STAGE/$probe_name"
  echo ok >"$probe"
  "${R[@]}" mkdir "$remote" >/dev/null 2>&1 || true
  if ! "${R[@]}" copyto "$probe" "$remote/$probe_name" >/dev/null; then
    return 1
  fi
  local rc=1
  rclone_wait_file "$cfg" "$remote" "$probe_name" && rc=0
  # удаляем пробный файл в любом случае, чтобы не оставлять мусор в облаке
  "${R[@]}" deletefile "$remote/$probe_name" >/dev/null 2>&1 || true
  return $rc
}

dest_nextcloud() { rclone_upload "$RC_FILE" "nc:/${NEXTCLOUD_DIR#/}"; }
dest_webdav()    { rclone_upload "$RC_FILE" "dav:/${WEBDAV_DIR#/}"; }
dest_s3()        { rclone_upload "$RC_FILE" "s3:/${S3_PREFIX#/}/${S3_BUCKET}"; }
dest_sftp()      { rclone_upload "$RC_FILE" "sftp:/${SFTP_DIR#/}"; }
dest_rclone()    { rclone_upload "${RCLONE_CONFIG_FILE:-}" "$RCLONE_REMOTE"; }

test_nextcloud() { rclone_probe "$RC_FILE" "nc:/${NEXTCLOUD_DIR#/}"; }
test_webdav()    { rclone_probe "$RC_FILE" "dav:/${WEBDAV_DIR#/}"; }
test_s3()        { rclone_probe "$RC_FILE" "s3:/${S3_PREFIX#/}/${S3_BUCKET}"; }
test_sftp()      { rclone_probe "$RC_FILE" "sftp:/${SFTP_DIR#/}"; }
test_rclone()    { rclone_probe "${RCLONE_CONFIG_FILE:-}" "$RCLONE_REMOTE"; }

dest_local() {
  local dir="${LOCAL_DIR%/}/${ROLE}"
  mkdir -p "$dir" || return 1
  cp -f "$ARCHIVE" "$dir/$ARCHIVE_NAME" || return 1
  cmp -s "$ARCHIVE" "$dir/$ARCHIVE_NAME" || { log "    копия не совпала с оригиналом"; return 1; }
  if [[ "$KEEP_DAYS" =~ ^[0-9]+$ && "$KEEP_DAYS" -gt 0 ]]; then
    find "$dir" -maxdepth 1 -type f -name "${ROLE}-*.tar.gz*" -mtime "+${KEEP_DAYS}" -delete 2>/dev/null \
      || log "    предупреждение: локальная ротация не удалась (не критично)"
  fi
  return 0
}

test_local() {
  local dir="${LOCAL_DIR%/}/${ROLE}"
  mkdir -p "$dir" || return 1
  local f="$dir/.pupun9-test-$$"
  echo ok >"$f" || return 1
  rm -f "$f"
  return 0
}

dest_telegram() {
  local api="${TELEGRAM_API_BASE%/}"
  local max_bytes=$(( TELEGRAM_MAX_MB * 1024 * 1024 ))
  local size
  size="$(stat -c %s "$ARCHIVE")"
  local -a files=()
  local split_dir=""

  if (( size > max_bytes )); then
    split_dir="$(mktemp -d "$STAGE/tgsplit.XXXXXX")"
    split -b "$max_bytes" -d -a 3 "$ARCHIVE" "$split_dir/${ARCHIVE_NAME}.part."
    mapfile -t files < <(find "$split_dir" -maxdepth 1 -type f -name '*.part.*' | sort)
    log "    архив больше ${TELEGRAM_MAX_MB} МБ — режу на ${#files[@]} частей"
  else
    files=("$ARCHIVE")
  fi

  local total=${#files[@]} idx=0 part base caption resp
  for part in "${files[@]}"; do
    idx=$((idx + 1))
    base="$(basename "$part")"
    caption="💾 Бэкап ${ROLE}@${HOSTTAG} · $(date '+%Y-%m-%d %H:%M')"
    (( total > 1 )) && caption+=" · часть ${idx}/${total}"
    [[ "$ARCHIVE_NAME" == *.age ]] && caption+=" · зашифрован (age)"

    resp="$(curl -fsS --max-time 900 \
      -F "chat_id=${TELEGRAM_CHAT_ID}" \
      -F "caption=${caption}" \
      -F "document=@${part};filename=${base}" \
      "${api}/bot${TELEGRAM_BOT_TOKEN}/sendDocument" 2>&1)" \
      || { log "    telegram sendDocument: ${resp:0:200}"; return 1; }
    case "$resp" in
      *'"ok":true'*) ;;
      *) log "    telegram api: ${resp:0:200}"; return 1 ;;
    esac
    (( idx < total )) && sleep 1
  done
  log "    отправлено в Telegram: ${#files[@]} файл(ов)"
  return 0
}

test_telegram() {
  local api="${TELEGRAM_API_BASE%/}" out
  out="$(curl -fsS --max-time 20 "${api}/bot${TELEGRAM_BOT_TOKEN}/getMe" 2>&1)" \
    || { log "    telegram getMe: ${out:0:160}"; return 1; }
  case "$out" in *'"ok":true'*) ;; *) log "    telegram getMe: ${out:0:160}"; return 1 ;; esac
  out="$(curl -fsS --max-time 20 -F "chat_id=${TELEGRAM_CHAT_ID}" "${api}/bot${TELEGRAM_BOT_TOKEN}/getChat" 2>&1)" \
    || { log "    telegram getChat: ${out:0:160}"; return 1; }
  case "$out" in *'"ok":true'*) ;; *) log "    telegram getChat: ${out:0:160}"; return 1 ;; esac
  return 0
}

# ---------------- команда test ----------------
if [[ "$CMD" == "test" ]]; then
  log "проверяю хранилища (роль $ROLE)..."
  FAILED_TEST=()
  run_test() {
    local name="$1"; shift
    if "$@"; then
      log "  ✓ $name — доступно"
    else
      log "  ✗ $name — ОШИБКА"
      FAILED_TEST+=("$name")
    fi
  }
  (( HAS_NC ))     && run_test "Nextcloud (${NEXTCLOUD_URL})" test_nextcloud
  (( HAS_WEBDAV )) && run_test "WebDAV (${WEBDAV_URL})" test_webdav
  (( HAS_S3 ))     && run_test "S3 (${S3_BUCKET})" test_s3
  (( HAS_SFTP ))   && run_test "SFTP (${SFTP_USER}@${SFTP_HOST})" test_sftp
  (( HAS_RCLONE )) && run_test "rclone (${RCLONE_REMOTE})" test_rclone
  (( HAS_TG ))     && run_test "Telegram (chat ${TELEGRAM_CHAT_ID})" test_telegram
  (( HAS_LOCAL ))  && run_test "Локально (${LOCAL_DIR})" test_local
  if (( ${#FAILED_TEST[@]} > 0 )); then
    die "недоступные хранилища: ${FAILED_TEST[*]}"
  fi
  log "все хранилища доступны ($DEST_COUNT)"
  exit 0
fi

# ---------------- сборка архива по роли ----------------
ARCHIVE_NAME="${ROLE}-${HOSTTAG}-${TS}.tar.gz"
ARCHIVE="${STAGE}/${ARCHIVE_NAME}"

# Доп. пути (EXTRA_PATHS) пакуются в отдельный extra.tar.gz; возвращает 0, если он создан.
build_extra_archive() {
  [[ -n "$EXTRA_PATHS" ]] || return 1
  local p found=() skipped=()
  for p in $EXTRA_PATHS; do
    if [[ -e "$p" ]]; then found+=("$p"); else skipped+=("$p"); fi
  done
  if (( ${#skipped[@]} > 0 )); then
    log "EXTRA_PATHS: не найдены, пропускаю: ${skipped[*]}"
  fi
  (( ${#found[@]} > 0 )) || return 1
  log "доп. пути: ${found[*]}"
  tar -czf "$STAGE/extra.tar.gz" \
    --exclude='__pycache__' --exclude='*.pyc' --exclude='*.log' \
    -C / "${found[@]}" || die "ошибка архивации EXTRA_PATHS"
  return 0
}

case "$ROLE" in
  bot)
    command -v su >/dev/null 2>&1 || die "нет su для дампа БД"
    [[ -d "$BOT_DIR" ]] || die "нет каталога бота: $BOT_DIR"

    log "дамп PostgreSQL (${BOT_DB_NAME})..."
    if [[ -n "$BOT_DB_DUMP_CMD" ]]; then
      eval "$BOT_DB_DUMP_CMD" >"$STAGE/db.dump" || die "ошибка выполнения BOT_DB_DUMP_CMD"
    else
      su - postgres -c "pg_dump -Fc --no-owner '${BOT_DB_NAME}'" >"$STAGE/db.dump" \
        || die "pg_dump не смог выгрузить БД ${BOT_DB_NAME} (нужен root и локальный postgres)"
    fi
    [[ -s "$STAGE/db.dump" ]] || die "дамп БД получился пустым"

    log "архивирую файлы бота (${BOT_ITEMS})..."
    BOT_EXISTING=()
    for item in $BOT_ITEMS; do
      [[ -e "$BOT_DIR/$item" ]] && BOT_EXISTING+=("$item")
    done
    [[ ${#BOT_EXISTING[@]} -gt 0 ]] || die "не найдено ни одного файла бота в $BOT_DIR (${BOT_ITEMS})"
    tar -czf "$STAGE/files.tar.gz" \
      --exclude='__pycache__' --exclude='*.pyc' --exclude='*.bak*' --exclude='*.before-*' \
      -C "$BOT_DIR" "${BOT_EXISTING[@]}" || die "ошибка архивации файлов бота"

    EXTRA_MEMBERS=()
    build_extra_archive && EXTRA_MEMBERS=(extra.tar.gz)
    tar -czf "$ARCHIVE" -C "$STAGE" db.dump files.tar.gz "${EXTRA_MEMBERS[@]}" \
      || die "ошибка сборки итогового архива"
    ;;

  web)
    WEB_EXISTING=()
    for item in $WEB_ITEMS; do
      [[ -e "$item" ]] && WEB_EXISTING+=("$item")
    done
    if [[ -n "$EXTRA_PATHS" ]]; then
      for item in $EXTRA_PATHS; do
        if [[ -e "$item" ]]; then
          WEB_EXISTING+=("$item")
        else
          log "EXTRA_PATHS: не найден, пропускаю: $item"
        fi
      done
    fi
    [[ ${#WEB_EXISTING[@]} -gt 0 ]] || die "не найдено ни одного пути для бэкапа (WEB_ITEMS)"
    log "архивирую веб-файлы: ${WEB_EXISTING[*]}"
    tar -czf "$ARCHIVE" \
      --exclude='__pycache__' --exclude='*.pyc' \
      --exclude='*.bak.*' --exclude='*.bak-*' --exclude='*.before-*' \
      --exclude='*.new' --exclude='logs/*' --exclude='*.log' \
      "${WEB_EXISTING[@]}" || die "ошибка архивации веб-файлов"
    ;;

  support)
    [[ -d "$SUPPORT_DIR" ]] || die "нет каталога поддержки: $SUPPORT_DIR"
    log "архивирую поддержку ($SUPPORT_DIR)..."

    # безопасный снимок SQLite (WAL) через python3
    DB_PATH="$SUPPORT_DIR/data/support.db"
    DB_EXTRA=()
    if [[ -f "$DB_PATH" ]]; then
      python3 - "$DB_PATH" "$STAGE/support.db.snapshot" <<'PY' || die "не удалось сделать снимок SQLite"
import sqlite3, sys
src = sqlite3.connect(sys.argv[1], timeout=30)
dst = sqlite3.connect(sys.argv[2])
with dst:
    src.backup(dst)
dst.close(); src.close()
PY
      DB_EXTRA=(-C "$STAGE" --transform 's,^support.db.snapshot$,data/support.db,' support.db.snapshot)
    fi

    EXTRA_MEMBERS=()
    if build_extra_archive; then
      EXTRA_MEMBERS=(-C "$STAGE" extra.tar.gz)
    fi

    tar -czf "$ARCHIVE" \
      --exclude='venv' --exclude='__pycache__' --exclude='*.pyc' --exclude='*.log' \
      --exclude='data/support.db' --exclude='data/support.db-wal' --exclude='data/support.db-shm' \
      "${DB_EXTRA[@]}" "${EXTRA_MEMBERS[@]}" \
      -C "$SUPPORT_DIR" . || die "ошибка архивации файлов поддержки"
    ;;

  panel)
    command -v docker >/dev/null 2>&1 || die "docker не установлен (нужен для дампа БД панели)"
    [[ -d "$PANEL_DIR" ]] || die "нет каталога панели: $PANEL_DIR"

    log "дамп БД панели Remnawave (контейнер ${PANEL_DB_CONTAINER})..."
    if [[ -n "$PANEL_DB_DUMP_CMD" ]]; then
      eval "$PANEL_DB_DUMP_CMD" >"$STAGE/db.dump" || die "ошибка выполнения PANEL_DB_DUMP_CMD"
    else
      docker exec "$PANEL_DB_CONTAINER" sh -c 'pg_dump -Fc -U "$POSTGRES_USER" "$POSTGRES_DB"' >"$STAGE/db.dump" \
        || die "pg_dump в контейнере ${PANEL_DB_CONTAINER} не сработал (контейнер запущен? верный PANEL_DB_CONTAINER?)"
    fi
    [[ -s "$STAGE/db.dump" ]] || die "дамп БД панели получился пустым"

    log "архивирую файлы панели (${PANEL_DIR})..."
    tar -czf "$STAGE/files.tar.gz" \
      --exclude='__pycache__' --exclude='*.pyc' --exclude='*.log' \
      -C "$PANEL_DIR" . || die "ошибка архивации файлов панели"

    EXTRA_MEMBERS=()
    build_extra_archive && EXTRA_MEMBERS=(extra.tar.gz)
    tar -czf "$ARCHIVE" -C "$STAGE" db.dump files.tar.gz "${EXTRA_MEMBERS[@]}" \
      || die "ошибка сборки итогового архива"
    ;;
esac

[[ -s "$ARCHIVE" ]] || die "итоговый архив пустой"

# ---------------- шифрование (age) ----------------
if [[ -n "$AGE_RECIPIENT" ]]; then
  command -v age >/dev/null 2>&1 || die "задан AGE_RECIPIENT, но age не установлен (apt-get install -y age)"
  log "шифрую архив (age → ${AGE_RECIPIENT:0:16}…)..."
  age -r "$AGE_RECIPIENT" -o "${ARCHIVE}.age" "$ARCHIVE" || die "age не смог зашифровать архив"
  rm -f "$ARCHIVE"
  ARCHIVE="${ARCHIVE}.age"
  ARCHIVE_NAME="${ARCHIVE_NAME}.age"
fi

[[ -s "$ARCHIVE" ]] || die "итоговый архив пустой"

SIZE="$(du -h "$ARCHIVE" | awk '{print $1}')"
SHA="$(sha256sum "$ARCHIVE" | awk '{print $1}')"
log "архив готов: $ARCHIVE_NAME ($SIZE, sha256=${SHA:0:16}…)"

# ---------------- отправка во все настроенные хранилища ----------------
FAILED=()
OK_LIST=()
run_dest() {
  local name="$1"; shift
  log "→ $name..."
  if "$@"; then
    log "  ✓ $name — OK"
    OK_LIST+=("$name")
  else
    log "  ✗ $name — ОШИБКА"
    FAILED+=("$name")
  fi
}

(( HAS_NC ))     && run_dest "Nextcloud:${NEXTCLOUD_DIR}/${ROLE}" dest_nextcloud
(( HAS_WEBDAV )) && run_dest "WebDAV:${WEBDAV_DIR}/${ROLE}" dest_webdav
(( HAS_S3 ))     && run_dest "S3:${S3_BUCKET}/${S3_PREFIX}/${ROLE}" dest_s3
(( HAS_SFTP ))   && run_dest "SFTP:${SFTP_USER}@${SFTP_HOST}:${SFTP_DIR}/${ROLE}" dest_sftp
(( HAS_RCLONE )) && run_dest "rclone:${RCLONE_REMOTE}/${ROLE}" dest_rclone
(( HAS_TG ))     && run_dest "Telegram:${TELEGRAM_CHAT_ID}" dest_telegram
(( HAS_LOCAL ))  && run_dest "Локально:${LOCAL_DIR}/${ROLE}" dest_local

if (( ${#FAILED[@]} > 0 )); then
  msg="⚠️ Бэкап ($ROLE@$HOSTTAG) загружен не во все хранилища. Ошибки: ${FAILED[*]}; успешно: ${OK_LIST[*]:-нет}"
  log "$msg"
  tg_notify "$msg"
  exit 1
fi

DONE_MSG="ГОТОВО: $ARCHIVE_NAME ($SIZE) → ${OK_LIST[*]}"
log "$DONE_MSG"
if [[ "$NOTIFY_ON_SUCCESS" == "1" ]]; then
  tg_notify "✅ Бэкап ($ROLE@$HOSTTAG): ${ARCHIVE_NAME} (${SIZE}) → ${OK_LIST[*]}"
fi
