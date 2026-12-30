#!/usr/bin/env bash
# =============================================================================
#  Pupun9 Backup Kit — установщик (запускать на сервере от root)
#
#  Быстрая установка одной командой (root):
#     curl -fsSL https://raw.githubusercontent.com/n3573r/pupun9-backup/main/install.sh | sudo bash -s -- bot
#     (вместо bot — web / support / panel)
#
#  Или локально:
#     sudo ./install.sh bot|web|support|panel [--no-timer] [--run-now]
#
#  Что делает:
#    - ставит rclone (если его нет);
#    - кладёт backup.sh в /usr/local/bin/pupun9-backup;
#    - создаёт /etc/pupun9-backup/backup.env из примера (если ещё нет) и ставит ROLE;
#    - ставит systemd-юнит + таймер (ежедневно ~03:30 + случайный разброс);
#    - с --run-now сразу запускает пробный бэкап (нужно сначала заполнить backup.env).
# =============================================================================
set -Eeuo pipefail

SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
ROLE=""
NO_TIMER=0
RUN_NOW=0

for arg in "$@"; do
  case "$arg" in
    bot|web|support|panel) ROLE="$arg" ;;
    --no-timer) NO_TIMER=1 ;;
    --run-now) RUN_NOW=1 ;;
    -h|--help)
      echo "Использование:"
      echo "  fast:    curl -fsSL https://raw.githubusercontent.com/n3573r/pupun9-backup/main/install.sh | sudo bash -s -- bot"
      echo "  локально: $0 bot|web|support|panel [--no-timer] [--run-now]"
      exit 0
      ;;
    *) echo "Неизвестный аргумент: $arg" >&2; exit 1 ;;
  esac
done

if [[ -z "$ROLE" ]]; then
  echo "Использование:" >&2
  echo "  fast:    curl -fsSL https://raw.githubusercontent.com/n3573r/pupun9-backup/main/install.sh | sudo bash -s -- bot" >&2
  echo "  локально: $0 bot|web|support|panel [--no-timer] [--run-now]" >&2
  echo "  bot     — сервер с Solo_bot (PostgreSQL + файлы бота)" >&2
  echo "  web     — веб-сервер (сайт, Caddy, solo-brick)" >&2
  echo "  support — сервер поддержки (pupunsup + SQLite)" >&2
  echo "  panel   — сервер панели Remnawave (/opt/remnawave + БД в docker)" >&2
  exit 1
fi

[[ "$(id -u)" -eq 0 ]] || { echo "Запусти от root (sudo)." >&2; exit 1; }

# Если запущено через curl|bash (рядом нет файлов) — скачиваем репозиторий во временный каталог.
CLEANUP_DIR=""
cleanup_bootstrap() { [[ -n "$CLEANUP_DIR" ]] && rm -rf "$CLEANUP_DIR" 2>/dev/null || true; }
trap cleanup_bootstrap EXIT

if [[ -z "$SCRIPT_DIR" || ! -f "$SCRIPT_DIR/backup.sh" || ! -f "$SCRIPT_DIR/backup.env.example" || ! -f "$SCRIPT_DIR/pupun9-backup.service" ]]; then
  echo "==> Файлов рядом нет — скачиваю Pupun9 Backup Kit с GitHub..."
  if ! command -v curl >/dev/null 2>&1; then
    if command -v apt-get >/dev/null 2>&1; then
      DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
      DEBIAN_FRONTEND=noninteractive apt-get install -y curl ca-certificates >/dev/null 2>&1 || true
    fi
  fi
  command -v curl >/dev/null 2>&1 || { echo "ОШИБКА: нужен curl (apt-get install -y curl ca-certificates)" >&2; exit 1; }
  PUPUN9_REPO="${PUPUN9_REPO:-n3573r/pupun9-backup}"
  PUPUN9_REF="${PUPUN9_REF:-main}"
  if [[ -n "${PUPUN9_TARBALL_URL:-}" ]]; then
    TARBALL_URL="$PUPUN9_TARBALL_URL"
  elif [[ "$PUPUN9_REF" == "main" || "$PUPUN9_REF" == "master" ]]; then
    TARBALL_URL="https://github.com/${PUPUN9_REPO}/archive/refs/heads/${PUPUN9_REF}.tar.gz"
  else
    TARBALL_URL="https://github.com/${PUPUN9_REPO}/archive/refs/tags/${PUPUN9_REF}.tar.gz"
  fi
  CLEANUP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pupun9-kit.XXXXXX")"
  curl -fsSL --retry 3 --connect-timeout 15 "$TARBALL_URL" -o "$CLEANUP_DIR/kit.tar.gz" \
    || { echo "ОШИБКА: не удалось скачать $TARBALL_URL" >&2; exit 1; }
  tar -xzf "$CLEANUP_DIR/kit.tar.gz" -C "$CLEANUP_DIR" || { echo "ОШИБКА: не удалось распаковать архив" >&2; exit 1; }
  SCRIPT_DIR="$(find "$CLEANUP_DIR" -maxdepth 1 -mindepth 1 -type d | head -1)"
  [[ -f "$SCRIPT_DIR/backup.sh" ]] || { echo "ОШИБКА: в архиве нет backup.sh" >&2; exit 1; }
  echo "    скачано: ${PUPUN9_REPO}@${PUPUN9_REF}"
fi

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
