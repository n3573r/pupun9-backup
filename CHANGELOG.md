# Changelog

## v1.0.2 — 2026-12-30

- Исправлено безобидное, но пугающее предупреждение `BASH_SOURCE[0]: unbound variable` при
  установке через `curl | bash` (fast install).

## v1.0.1 — 2026-12-30

- Быстрая установка одной командой по ссылке (без git clone):
  ```bash
  curl -fsSL https://raw.githubusercontent.com/n3573r/pupun9-backup/main/install.sh | sudo bash -s -- bot
  ```
  (вместо `bot` — `web`, `support` или `panel`).
- `install.sh` при запуске через `curl | bash` сам скачивает архив репозитория с GitHub во временный
  каталог и ставит всё оттуда; локальный запуск из папки работает как раньше.
- Можно указать версию: `PUPUN9_REF=v1.0.0`, или свой форк: `PUPUN9_REPO=user/repo`.

## v1.0.0 — 2026-12-30

Первый публичный релиз **Pupun9 Backup Kit**.

### Возможности
- Роли серверов: `bot` (Solo_bot: дамп PostgreSQL + файлы), `web` (сайт, Caddy, solo-brick),
  `support` (pupunsup: код, `.env`, SQLite-снимок, uploads), `panel` (Remnawave: дамп БД из
  контейнера + `/opt/remnawave`).
- Хранилища (можно включить сразу несколько): Nextcloud, любой WebDAV (Яндекс.Диск, ownCloud…),
  S3-совместимые (Selectel, Timeweb, Yandex Object Storage, VK Cloud, MinIO, R2, B2, AWS),
  SFTP, Telegram (с разбиением больших файлов на части), любой rclone-remote (Google Drive,
  Dropbox, OneDrive, Яндекс.Диск, pCloud, Mega…), локальная/сетевая папка.
- Резервное копирование по расписанию: systemd timer (ежедневно ~03:30 + случайный разброс) или cron.
- Ротация архивов по `KEEP_DAYS` в каждом хранилище.
- Опциональное шифрование архивов `age` (`AGE_RECIPIENT`).
- Дополнительные пути `EXTRA_PATHS` (свои папки/файлы в архив) и настройка списков в `BOT_ITEMS`/`WEB_ITEMS`.
- Интерактивное меню `pupun9-backup`: бэкап сейчас, проверка хранилищ, логи, таймер, настройки
  (секреты замаскированы), мастер настройки, шпаргалка по восстановлению.
- Установщик `install.sh`: ставит `rclone`/`age`, скрипт, конфиг и таймер.
- Конфиг с секретами — только `/etc/pupun9-backup/backup.env` (`chmod 600`, в `.gitignore`).
- Подробная документация в `README.md` (настройка, все переменные, восстановление, частые проблемы).
