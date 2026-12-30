#!/usr/bin/env bash
# =============================================================================
#  Pupun9 Backup Kit — установщик (запускать на сервере от root)
#
#  Использование:
#     sudo ./install.sh bot|web|support [--no-timer] [--run-now]
#
#  Что делает:
#    - ставит rclone (если его нет);
#    - кладёт backup.sh в /usr/local/bin/pupun9-backup;
#    - создаёт /etc/pupun9-backup/backup.env из примера (если ещё нет) и ставит ROLE;
#    - ставит systemd-юнит + таймер (ежедневно ~03:30 + случайный разброс);
#    - с --run-now сразу запускает пробный бэкап (нужно сначала заполнить backup.env).
# =============================================================================
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROLE=""
NO_TIMER=0
RUN_NOW=0

for arg in "$@"; do
  case "$arg" in
    bot|web|support|panel) ROLE="$arg" ;;
    --no-timer) NO_TIMER=1 ;;
    --run-now) RUN_NOW=1 ;;
    -h|--help)
      echo "Использование: $0 bot|web|support [--no-timer] [--run-now]"
      exit 0
      ;;
    *) echo "Неизвестный аргумент: $arg" >&2; exit 1 ;;
  esac
done

if [[ -z "$ROLE" ]]; then
  echo "Использование: $0 bot|web|support [--no-timer] [--run-now]" >&2
  echo "  bot     — сервер с Solo_bot (PostgreSQL + файлы бота)" >&2
  echo "  web     — веб-сервер (сайт, Caddy, solo-brick)" >&2
  echo "  support — сервер поддержки (pupunsup + SQLite)" >&2
  echo "  panel   — сервер панели Remnawave (/opt/remnawave + БД в docker)" >&2
  exit 1
fi

[[ "$(id -u)" -eq 0 ]] || { echo "Запусти от root (sudo)." >&2; exit 1; }

echo "==> Устанавливаю rclone (и age для шифрования, если есть в apt)..."
if ! command -v rclone >/dev/null 2>&1 || ! command -v age >/dev/null 2>&1; then
  if command -v apt-get >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
    DEBIAN_FRONTEND=noninteractive apt-get install -y rclone age >/dev/null 2>&1 || true
  fi
fi
if ! command -v rclone >/dev/null 2>&1; then
  echo "    пакет rclone не установился через apt — ставлю официальным скриптом..."
  curl -fsSL https://rclone.org/install.sh | bash >/dev/null 2>&1 || true
fi
if ! command -v rclone >/dev/null 2>&1; then
  echo "ОШИБКА: rclone не установлен. Поставь вручную: https://rclone.org/install/" >&2
  exit 1
fi
echo "    rclone: $(rclone version | head -1)"
command -v age >/dev/null 2>&1 && echo "    age: $(age --version 2>/dev/null || echo 'установлен')" || echo "    age: не установлен (нужен только при AGE_RECIPIENT)"

echo "==> Устанавливаю скрипт в /usr/local/bin/pupun9-backup..."
install -m 0755 "$SCRIPT_DIR/backup.sh" /usr/local/bin/pupun9-backup

echo "==> Конфиг /etc/pupun9-backup/backup.env..."
install -d -m 0700 /etc/pupun9-backup
FRESH_ENV=0
if [[ ! -f /etc/pupun9-backup/backup.env ]]; then
  install -m 0600 "$SCRIPT_DIR/backup.env.example" /etc/pupun9-backup/backup.env
  sed -i -E "s/^ROLE=.*/ROLE=${ROLE}/" /etc/pupun9-backup/backup.env
  FRESH_ENV=1
  echo "    создан из примера, ROLE=${ROLE}. Заполни нужные хранилища (NEXTCLOUD_*, S3_*, WEBDAV_*, SFTP_*, TELEGRAM_*, RCLONE_REMOTE, LOCAL_DIR) в /etc/pupun9-backup/backup.env"
else
  echo "    уже существует — не трогаю (проверь, что ROLE=$(grep -E '^ROLE=' /etc/pupun9-backup/backup.env | cut -d= -f2))"
fi

if [[ "$NO_TIMER" -eq 0 ]] && command -v systemctl >/dev/null 2>&1; then
  echo "==> systemd: сервис + таймер (ежедневно ~03:30)..."
  install -m 0644 "$SCRIPT_DIR/pupun9-backup.service" /etc/systemd/system/pupun9-backup.service
  install -m 0644 "$SCRIPT_DIR/pupun9-backup.timer" /etc/systemd/system/pupun9-backup.timer
  systemctl daemon-reload
  systemctl enable --now pupun9-backup.timer >/dev/null 2>&1 || true
  echo "    таймер: $(systemctl is-enabled pupun9-backup.timer 2>/dev/null || echo '?') / $(systemctl is-active pupun9-backup.timer 2>/dev/null || echo '?')"
else
  echo "==> systemd таймер не ставил (--no-timer или нет systemd)."
  echo "    Добавь в cron от root, например: 30 3 * * * /usr/local/bin/pupun9-backup >> /var/log/pupun9-backup.log 2>&1"
fi

echo
if [[ "$FRESH_ENV" -eq 1 ]]; then
  echo "Готово! Дальше:"
  echo "  1) nano /etc/pupun9-backup/backup.env   # заполни хранилище(а)"
  echo "  2) pupun9-backup test                    # проверить доступность хранилищ"
  echo "  3) pupun9-backup                         # пробный запуск"
  echo "  4) tail -n 20 /var/log/pupun9-backup.log"
else
  echo "Готово!"
  if [[ "$RUN_NOW" -eq 1 ]]; then
    echo "==> Пробный запуск pupun9-backup backup..."
    /usr/local/bin/pupun9-backup backup
  else
    echo "Пробный запуск: pupun9-backup"
  fi
fi
