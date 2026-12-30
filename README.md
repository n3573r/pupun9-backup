# Pupun9 Backup Kit

Универсальный набор для автоматических бэкапов проекта (**Solo_bot + сайт Solo-Brick + сервис
поддержки**) сразу в **несколько хранилищ**: Nextcloud, любой WebDAV, S3-совместимые (Selectel,
Timeweb, Yandex Object Storage, VK Cloud, MinIO, R2, B2, AWS), SFTP, Telegram, любой
rclone-remote (Google Drive, Dropbox, OneDrive, Яндекс.Диск, pCloud, Mega…) и локальный/сетевой
диск. Раскладывается на 1–3 сервера, каждый делает свой бэкап и отправляет его во все
настроенные хранилища. Хранит последние N дней (ротация в каждом хранилище).

- Зависимости: `bash`, `tar`, `curl`; `rclone` — для облачных хранилищ (ставится установщиком);
  `pg_dump`/`su` — для роли `bot`; `python3` — для снимка SQLite в роли `support`;
  `age` — только если включено шифрование.
- Секреты — только в `/etc/pupun9-backup/backup.env` (`chmod 600`); файл в `.gitignore` и в git не попадает.
- Логи — `/var/log/pupun9-backup.log`.
- Расписание — systemd timer (ежедневно ~03:30 + случайный разброс до 15 минут), можно cron.
- Команды:
  - `pupun9-backup` — в терминале открывает **интерактивное меню**: бэкап, проверка хранилищ, логи, таймер, настройки, **мастер настройки** (выбор хранилищ, ввод логинов/паролей/папок, какие папки бэкапить, срок хранения, шифрование) и шпаргалка по восстановлению; в systemd/cron (без TTY) — сразу запускает бэкап;
  - `pupun9-backup menu` — открыть меню явно;
  - `pupun9-backup backup` — собрать архив и отправить во все настроенные хранилища;
  - `pupun9-backup test` — проверить доступность всех настроенных хранилищ (без создания архива);
  - `pupun9-backup help` — справка.

## Быстрый старт (самому, 3 шага)

1. **Установить одной командой** (root; вместо `bot` можно `web` / `support` / `panel`):
   ```bash
   curl -fsSL https://raw.githubusercontent.com/n3573r/pupun9-backup/main/install.sh | sudo bash -s -- bot
   ```
   Установщик сам скачает нужные файлы с GitHub, поставит `rclone`/`age`, скрипт
   `/usr/local/bin/pupun9-backup`, конфиг и ежедневный таймер.

   <details>
   <summary>Другие способы установки (git clone / локальная папка)</summary>

   ```bash
   git clone https://github.com/n3573r/pupun9-backup.git /root/pupun9-backup
   cd /root/pupun9-backup
   chmod +x backup.sh install.sh
   ./install.sh bot        # или web / support / panel
   ```
   Можно и просто скопировать папку на сервер — git не обязателен.
   </details>
2. **Заполнить `/etc/pupun9-backup/backup.env`** — минимум своё хранилище. Пример для Nextcloud:
   ```ini
   ROLE=bot
   NEXTCLOUD_URL=https://cloud.example.com
   NEXTCLOUD_USER=user@example.com
   NEXTCLOUD_APP_PASSWORD=...   # Настройки → Безопасность → Пароли приложений (НЕ основной пароль)
   NEXTCLOUD_DIR=backup
   KEEP_DAYS=14
   ```
   Другие хранилища (S3, WebDAV, SFTP, Telegram, Google Drive/rclone, локальная папка) — по желанию, просто добавь их блок из раздела «Хранилища» ниже; можно сразу несколько.
3. **Проверить и запустить:**
   ```bash
   pupun9-backup test     # проверит доступность хранилищ
   pupun9-backup          # откроет меню: 1 — сделать бэкап прямо сейчас
   ```
   Дальше бэкап сам будет уходить каждый день ночью; старые архивы старше `KEEP_DAYS` удаляются автоматически.

> Всё то же самое можно настроить **без ручного редактирования файла**: `pupun9-backup` → **6) Мастер настройки** —
> выбрать хранилища (Nextcloud, WebDAV, S3, SFTP, Telegram, rclone, локальная папка), ввести адрес/логин/пароль/папку,
> указать свои папки для бэкапа, срок хранения и шифрование. Сохраняется сразу в `backup.env`.

## Что бэкапится

| Роль (`ROLE`) | Сервер | Что попадает в архив |
|---|---|---|
| `bot` | API-сервер с Solo_bot | дамп PostgreSQL (`pg_dump -Fc`), `settings/`, `modules/`, `hooks/`, `.env` (список настраивается `BOT_ITEMS`) |
| `web` | Веб-сервер (Caddy + Solo-Brick + `/app`) | `/var/www/p9`, `/etc/caddy/Caddyfile`, `/root/p9_htmlfix_proxy.py`, `/root/solo-brick/.env`, `docker-compose.yml`, `/root/solo-brick-ops` (список настраивается `WEB_ITEMS`); временные копии `*.bak*`, `*.new`, логи исключаются |
| `support` | Сервер поддержки (pupunsup) | код `app/`, `.env`, `certs/`, `data/uploads/`, консистентный снимок SQLite `data/support.db`; исключаются `venv/`, `__pycache__/`, логи |
| `panel` | Сервер панели Remnawave (docker) | дамп PostgreSQL из контейнера `remnawave-db` (`pg_dump -Fc`) + весь `/opt/remnawave` (`.env`, `docker-compose.yml`, `nginx.conf`, `subpage/`, скрипты); Redis не бэкапится (кэш) |

Имя архива: `{role}-{hostname}-{YYYYmmdd-HHMMSS}.tar.gz` (при включённом шифровании — `.tar.gz.age`).
Внутри для ролей `bot` и `panel` — `db.dump` + `files.tar.gz`. Если задан `EXTRA_PATHS` — в архив
добавляется `extra.tar.gz` с указанными дополнительными папками/файлами (для `bot`/`panel`/`support`;
для роли `web` пути из `EXTRA_PATHS`/`WEB_ITEMS` просто включаются в архив).

В облачных хранилищах файлы ложатся в подпапку роли:
```
<NEXTCLOUD_DIR>/bot/      bot-<host>-<timestamp>.tar.gz
<NEXTCLOUD_DIR>/web/      web-<host>-<timestamp>.tar.gz
<NEXTCLOUD_DIR>/support/  support-<host>-<timestamp>.tar.gz
<NEXTCLOUD_DIR>/panel/    panel-<host>-<timestamp>.tar.gz
```
(для S3 — `<S3_PREFIX>/<bucket>/<role>/...`, для WebDAV/SFTP/rclone/LOCAL — аналогично `.../<role>/...`).

## 1. Хранилища

Можно включить **любую комбинацию**: достаточно заполнить обязательные переменные нужного
блока в `backup.env`; хранилища без настроек просто пропускаются. Если какое-то из включённых
хранилищ не приняло архив — команда завершится с ошибкой и напишет, какие именно (в остальные
архив при этом будет загружен).

### Nextcloud / ownCloud (WebDAV)
```ini
NEXTCLOUD_URL=https://cloud.example.com
NEXTCLOUD_USER=user@example.com
NEXTCLOUD_APP_PASSWORD=...      # Nextcloud → Настройки → Безопасность → Пароли приложений
NEXTCLOUD_DIR=Pupun9Backups
```
Папку создавать не нужно — скрипт создаст её и подпапки ролей сам.

### Любой WebDAV (Яндекс.Диск, HiDrive, Box, ownCloud…)
```ini
WEBDAV_URL=https://webdav.yandex.ru
WEBDAV_USER=login
WEBDAV_PASSWORD=...             # пароль приложения
WEBDAV_VENDOR=other             # nextcloud | owncloud | other
WEBDAV_DIR=Pupun9Backups
```
Для Яндекс.Диска: `WEBDAV_URL=https://webdav.yandex.ru`, логин от Яндекса и **пароль приложения**
(создаётся в Яндекс ID → Безопасность → Пароли приложений → «Файлы и WebDAV»).

### S3-совместимые хранилища
```ini
S3_ENDPOINT=https://s3.twcstorage.ru        # у AWS можно оставить пустым
S3_BUCKET=pupun9-backup
S3_ACCESS_KEY=...
S3_SECRET_KEY=...
S3_REGION=ru-1                              # для AWS — свой регион; для многих — us-east-1
S3_PROVIDER=Other                           # Other | AWS | Minio | Cloudflare | ...
S3_ACL=private
S3_FORCE_PATH_STYLE=                        # true — для MinIO/некоторых S3
S3_PREFIX=Pupun9Backups
```
Подходят Selectel, Timeweb, Yandex Object Storage, VK Cloud, MinIO, Cloudflare R2, Backblaze B2
(S3 API) и т.п. Для каждого провайдера возьмите endpoint и ключи в его панели.

### SFTP
```ini
SFTP_HOST=backup.example.com
SFTP_PORT=22
SFTP_USER=backup
SFTP_PASSWORD=...               # или
SFTP_KEY_FILE=/root/.ssh/id_backup   # путь к приватному ключу (chmod 600)
SFTP_DIR=/backups/Pupun9Backups
```

### Telegram (бот)
```ini
TELEGRAM_BOT_TOKEN=123456:ABC...
TELEGRAM_CHAT_ID=-1001234567890     # или ваш личный chat_id
TELEGRAM_API_BASE=https://api.telegram.org
TELEGRAM_MAX_MB=45                  # максимум 50 МБ; больше — режется на части и шлётся частями
```
Архив приходит документом с подписью (роль, хост, дата). Для файлов >50 МБ можно поднять
локальный Bot API server и указать `TELEGRAM_API_BASE=http://127.0.0.1:8081`.
Ротации в Telegram нет (история чата — вручную).

### Любой rclone-remote (Google Drive, Dropbox, OneDrive, Яндекс.Диск, pCloud, Mega…)
Один раз настройте remote в rclone (OAuth в браузере):
```bash
rclone config          # создать remote, например gdrive
rclone lsd gdrive:     # проверить
```
Затем:
```ini
RCLONE_REMOTE=gdrive:Pupun9Backups
RCLONE_CONFIG_FILE=    # пусто = /root/.config/rclone/rclone.conf; можно указать другой путь
```
Так поддерживаются все 70+ бэкендов rclone; для OAuth-сервисов (Google Drive, Dropbox, OneDrive,
Яндекс.Диск) это основной способ.

### Локально / NAS / смонтированный сетевой диск
```ini
LOCAL_DIR=/mnt/nas/pupun9-backups
```
Архив копируется в `${LOCAL_DIR}/${ROLE}/` с проверкой `cmp` и ротацией. Подходит для SMB/NFS-шары,
подключённой в `/mnt/...`, или `rclone mount`.

## 2. Шифрование (опционально, age)

Все архивы можно шифровать перед отправкой **в любое хранилище** асимметричным [age](https://age-encryption.org/):
```bash
age-keygen -o age-key.txt         # СДЕЛАТЬ НЕ НА СЕРВЕРЕ (или сразу унести приватный ключ)
# в выводе будет: Public key: age1...
```
В `backup.env`:
```ini
AGE_RECIPIENT=age1...             # только ПУБЛИЧНЫЙ ключ; приватный ключ на сервере не хранить!
```
Архивы получают расширение `.tar.gz.age`. Расшифровка и распаковка:
```bash
age -d -i age-key.txt support-host-20260101-033000.tar.gz.age | tar -xzf - -C /tmp/restore
```
Если `AGE_RECIPIENT` пуст — архивы не шифруются. Пакет `age` ставится установщиком (если доступен в apt).

## 3. Установка на сервер

Нужен `root`. Скопируй файлы репозитория на сервер (например, в `/root/pupun9-backup`) и запусти:

```bash
cd /root/pupun9-backup
chmod +x backup.sh install.sh
./install.sh bot        # на API-сервере с Solo_bot
# ./install.sh web      # на веб-сервере
# ./install.sh support  # на сервере поддержки
# ./install.sh panel    # на сервере панели Remnawave
```

Установщик:
- поставит `rclone` (и `age`), если их нет;
- положит скрипт в `/usr/local/bin/pupun9-backup`;
- создаст `/etc/pupun9-backup/backup.env` из `backup.env.example` (600) и пропишет `ROLE`;
- поставит и включит `pupun9-backup.timer` (ежедневно в 03:30 + случайный разброс до 15 минут).

Затем открой `/etc/pupun9-backup/backup.env` и заполни нужные блоки:
```ini
ROLE=bot
KEEP_DAYS=14

NEXTCLOUD_URL=https://cloud.example.com
NEXTCLOUD_USER=user@example.com
NEXTCLOUD_APP_PASSWORD=...
NEXTCLOUD_DIR=Pupun9Backups
# при желании — ещё хранилища (S3 / SFTP / Telegram / RCLONE_REMOTE / LOCAL_DIR)
```

Проверка хранилищ и пробный бэкап:
```bash
pupun9-backup test        # проверит доступность всех включённых хранилищ
pupun9-backup             # собрать и отправить прямо сейчас
tail -n 20 /var/log/pupun9-backup.log
```

Ожидаемая последняя строка:
```
ГОТОВО: bot-<host>-<timestamp>.tar.gz (14M) → Nextcloud:Pupun9Backups/bot
```

### Без systemd / вручную
```bash
./install.sh bot --no-timer
crontab -e
# 30 3 * * * /usr/local/bin/pupun9-backup >> /var/log/pupun9-backup.log 2>&1
```

### Управление таймером
- `systemctl start pupun9-backup.service` — запустить прямо сейчас;
- `systemctl list-timers pupun9-backup.timer` — когда следующий запуск;
- `journalctl -u pupun9-backup.service` — лог systemd (плюс `/var/log/pupun9-backup.log`).

## 4. Все переменные

| Переменная | По умолчанию | Описание |
|---|---|---|
| `ROLE` | — | `bot` / `web` / `support` / `panel` (обязательно) |
| `KEEP_DAYS` | `14` | сколько дней хранить архивы роли в каждом хранилище (`0` — не удалять) |
| `NEXTCLOUD_URL`, `NEXTCLOUD_USER`, `NEXTCLOUD_APP_PASSWORD`, `NEXTCLOUD_DIR` | `Pupun9Backups` | Nextcloud (WebDAV) |
| `WEBDAV_URL`, `WEBDAV_USER`, `WEBDAV_PASSWORD`, `WEBDAV_VENDOR`, `WEBDAV_DIR` | `other`, `Pupun9Backups` | любой WebDAV |
| `S3_ENDPOINT`, `S3_BUCKET`, `S3_ACCESS_KEY`, `S3_SECRET_KEY`, `S3_REGION`, `S3_PROVIDER`, `S3_ACL`, `S3_FORCE_PATH_STYLE`, `S3_PREFIX` | `us-east-1`, `Other`, `private`, `Pupun9Backups` | S3-совместимые |
| `SFTP_HOST`, `SFTP_PORT`, `SFTP_USER`, `SFTP_PASSWORD`, `SFTP_KEY_FILE`, `SFTP_DIR` | `22`, `/backups/Pupun9Backups` | SFTP |
| `RCLONE_REMOTE`, `RCLONE_CONFIG_FILE` | — | любой rclone-remote (`remote:path`) |
| `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`, `TELEGRAM_API_BASE`, `TELEGRAM_MAX_MB` | `https://api.telegram.org`, `45` | отправка в Telegram |
| `LOCAL_DIR` | — | локальная/сетевая папка |
| `AGE_RECIPIENT` | — | публичный ключ age для шифрования архивов |
| `NOTIFY_TG_BOT_TOKEN`, `NOTIFY_TG_CHAT_ID` | из Telegram-хранилища | уведомления об ошибках/успехе в Telegram |
| `NOTIFY_ON_SUCCESS` | `0` | `1` — присылать уведомление и об успешном бэкапе (об ошибках — всегда) |
| `BOT_DIR`, `BOT_DB_NAME`, `BOT_DB_DUMP_CMD`, `BOT_ITEMS` | `/root/Solo_bot`, `bot_bd1`, — , `settings modules hooks .env` | роль `bot` |
| `WEB_ITEMS` | `/var/www/p9 /etc/caddy/Caddyfile /root/p9_htmlfix_proxy.py /root/solo-brick/.env /root/solo-brick/docker-compose.yml /root/solo-brick-ops` | роль `web` |
| `SUPPORT_DIR` | `/root/pupunsup` | роль `support` |
| `PANEL_DIR`, `PANEL_DB_CONTAINER`, `PANEL_DB_DUMP_CMD` | `/opt/remnawave`, `remnawave-db`, — | роль `panel`: каталог панели, контейнер БД, своя команда дампа |
| `EXTRA_PATHS` | — | дополнительные абсолютные пути (папки/файлы) для любой роли, кладутся в `extra.tar.gz` |
| `LOG_FILE`, `TMP_DIR`, `LOCK_FILE` | `/var/log/pupun9-backup.log`, `/var/tmp`, `/var/lock/pupun9-backup.lock` | служебные пути |

## 5. Восстановление

### Роль `bot` (API-сервер)
```bash
# 1) распаковать архив
mkdir -p /tmp/restore && tar -xzf bot-<host>-<ts>.tar.gz -C /tmp/restore
# (если архив .age: age -d -i age-key.txt bot-<host>-<ts>.tar.gz.age | tar -xzf - -C /tmp/restore)
# 2) БД (осторожно — перезапишет данные; сначала сделай свежий дамп!)
su - postgres -c "pg_restore --clean --if-exists --no-owner -d bot_bd1 /tmp/restore/db.dump"
# или в новую БД: createdb bot_bd1_restore && pg_restore -d bot_bd1_restore /tmp/restore/db.dump
# 3) файлы бота (settings/, modules/, hooks/, panels/, .env)
tar -xzf /tmp/restore/files.tar.gz -C /root/Solo_bot
# 4) если в архиве есть extra.tar.gz (EXTRA_PATHS) — распаковать в корень:
[ -f /tmp/restore/extra.tar.gz ] && tar -xzf /tmp/restore/extra.tar.gz -C /
systemctl restart bot.service
```

### Роль `web`
```bash
tmp=$(mktemp -d)
tar -xzf web-<host>-<ts>.tar.gz -C "$tmp"
ls -R "$tmp" | head
cp -a "$tmp/var/www/p9/." /var/www/p9/
cp -a "$tmp/etc/caddy/Caddyfile" /etc/caddy/Caddyfile
cp -a "$tmp/root/." /root/      # прокси, solo-brick/.env, solo-brick-ops — по необходимости
caddy validate --config /etc/caddy/Caddyfile && systemctl reload caddy
```
После восстановления — прогнать `healthcheck.sh` (из `/root/solo-brick-ops`).

### Роль `support`
```bash
systemctl stop pupunsup
tar -xzf support-<host>-<ts>.tar.gz -C /root/pupunsup
# если в архиве есть extra.tar.gz (EXTRA_PATHS) — распаковать в корень:
[ -f /root/pupunsup/extra.tar.gz ] && tar -xzf /root/pupunsup/extra.tar.gz -C / && rm -f /root/pupunsup/extra.tar.gz
systemctl start pupunsup
curl -sk https://127.0.0.1:8443/health
```
(в архиве уже лежит консистентный снимок `data/support.db`).

### Роль `panel` (сервер Remnawave)
```bash
mkdir -p /tmp/restore && tar -xzf panel-<host>-<ts>.tar.gz -C /tmp/restore
# БД (перезапишет данные; контейнер remnawave-db уже должен быть запущен)
docker exec -i remnawave-db sh -c 'pg_restore --clean --if-exists --no-owner -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < /tmp/restore/db.dump
# файлы панели
tar -xzf /tmp/restore/files.tar.gz -C /opt/remnawave
[ -f /tmp/restore/extra.tar.gz ] && tar -xzf /tmp/restore/extra.tar.gz -C /
cd /opt/remnawave && docker compose up -d
docker ps --format '{{.Names}} | {{.Status}}'
```
> Полное восстановление на чистый сервер: сначала поставить панель (compose), затем восстановить файлы из архива и БД, затем `docker compose up -d`.

## 6. Безопасность

- `backup.env` содержит пароли/токены — храни только на сервере (`chmod 600`, владелец root), не коммить в git и не показывай в чатах/скриншотах. Файл уже в `.gitignore`.
- Для облаков используй отдельные **пароли приложений/токены** с ограниченными правами — их можно отозвать в любой момент.
- Архивы содержат секреты (`.env`, `settings/config.py`, дамп БД, БД поддержки) — храни их в защищённой папке облака, не давай публичных ссылок; при желании включи шифрование `age`.
- Скрипт не удаляет ничего на сервере; в хранилищах удаляются только архивы своей роли старше `KEEP_DAYS`.
- Проверь восстановление хотя бы один раз: бэкап, который не проверяли, — не бэкап.

## 7. Частые проблемы

| Симптом | Причина / решение |
|---|---|
| `rclone не установлен` | установщик ставит rclone; вручную: `apt-get install -y rclone` или `curl https://rclone.org/install.sh \| bash` |
| `pg_dump ... Permission denied` / `peer authentication failed` | запускай от root, PostgreSQL локальный; либо задай `BOT_DB_DUMP_CMD="PGPASSWORD=... pg_dump -h 127.0.0.1 -U ... -Fc bot_bd1"` |
| `401 Unauthorized` (Nextcloud/WebDAV) | неверный логин или пароль приложения; проверь, что `NEXTCLOUD_URL`/`WEBDAV_URL` — корень без `/remote.php/...` (для Nextcloud) |
| `файл после загрузки не найден` | нет прав на запись в папку/бакет; для S3 проверь `S3_PREFIX`, `S3_REGION`, `S3_FORCE_PATH_STYLE=true` для MinIO |
| `задан AGE_RECIPIENT, но age не установлен` | `apt-get install -y age` (или `pupun9-backup` поставить с установщиком) |
| Telegram не принимает файл | больше 50 МБ — уменьши `TELEGRAM_MAX_MB` (будет резать на части) или подними локальный Bot API server |
| `panel`: `pg_dump в контейнере remnawave-db не сработал` | проверь `docker ps`, имя контейнера БД (`PANEL_DB_CONTAINER`) и что внутри контейнера есть `pg_dump` (образ `postgres:…`) |
| Архив слишком большой | исключи лишнее через `BOT_ITEMS`/`WEB_ITEMS`, уменьши `KEEP_DAYS` |
| Несколько хранилищ: одно упало | команда вернёт ошибку и напишет список упавших; архив в остальные уже загружен, повтори `pupun9-backup` после починки |

## 8. Лицензия

MIT — используй, меняй, делись с другими.
