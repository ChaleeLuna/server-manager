# Database menu: PostgreSQL in Docker, backup / restore, Google Drive, Telegram

## Intent
The owner runs apps and websites on their servers and needs a PostgreSQL database for
them, managed from the same TUI as everything else: install it, create databases and
database users for the apps, back up and restore, and keep backup copies off the
server (Google Drive), so a dead server does not take the data with it. Every action
that matters reports to Telegram the same way Alerts already do.

## Decisions (user)
- New main-menu entry **Database**; PostgreSQL runs in **Docker**.
- Docker is driven by a **docker compose** file the tool writes (chosen over plain
  `docker run`: config visible in one file, upgrades are a one-line change).
- Features: create DB, create DB user, backup, restore, upload to Google Drive with
  **rclone**.
- **Telegram messages** (same format as Alerts: host, text, time) when these succeed:
  create DB, create DB user, backup, restore, upload to Google Drive. Failures of
  the same actions are reported too.
- Apps (designed later) run in **docker compose** and connect to this **central**
  PostgreSQL over a shared Docker network.
- Backups go to Google Drive **unencrypted** (owner's choice).
- Builder's call, stated to the user and not objected to: the tool **owns one
  PostgreSQL** per server (it creates and manages it); it does not adopt Postgres
  containers from app compose files.

## Goals / non-goals / anti-goals
- Goals: a non-expert admin can go from nothing to "app connects to its own database,
  backed up daily to Google Drive, Telegram tells me it worked" without a shell.
- Non-goals: managing other database engines; managing Postgres containers the tool
  did not create; replication / high availability; point-in-time recovery (WAL
  archiving); a SQL console beyond opening `psql`.
- Anti-goals:
  - The database port reachable from the internet by default.
  - A restore that destroys the current data with no way back.
  - Passwords printed into logs, Telegram messages, or the audit log.
  - Backups that "succeed" while producing an empty or broken file.

## Approaches
- **A. docker compose file (chosen).** `/etc/server-manager/postgres/compose.yml`,
  `docker compose up -d`. Visible config, easy upgrade; needs the compose plugin,
  which Docker's official install includes.
- B. `docker run` directly. Fewer moving parts, but config is hidden in a command and
  upgrades mean re-creating the container with every option repeated.
- Native apt PostgreSQL was not considered: the user asked for Docker.

## Design

### Module
`lib/modules/45-database/` (between SSH Manager and Log Viewer), registered as
`register_module "Database" "PostgreSQL in Docker: databases, users, backups"`.
All fixed menus use `UI_NOTAGS=1` and the "<Item> - <what it does>" style (see
`docs/superpowers/specs/2026-12-24-clear-menu-text-design.md`). Data pickers
(databases, users, backup files) keep their tags.

### Files on the server
- `/etc/server-manager/postgres/compose.yml` - written by the tool.
- `/etc/server-manager/postgres/postgres.env` - `POSTGRES_PASSWORD=...` (mode 600,
  root). Superuser is `postgres`.
- `/etc/server-manager/postgres/settings.conf` - tool settings (image tag, schedule
  time, keep counts, Drive folder), same `KEY=value` style as `alerts.conf`.
- `/etc/server-manager/postgres/credentials` - one line per DB user the tool created:
  `user database password` (mode 600). Lets "Show connection info" work later.
- Data: `/var/lib/server-manager/postgres/data` (bind mount).
- Local backups: `/var/backups/server-manager/postgres/`.
- rclone config: `/etc/server-manager/rclone.conf` (mode 600), always passed with
  `--config`, so the tool never touches a user's own rclone setup.

### compose.yml (the shape)
- service `postgres`, image `postgres:17` (tag stored in settings; changeable via
  "Upgrade"), container name `server-manager-postgres`, `restart: unless-stopped`.
- `ports: ["127.0.0.1:<PORT>:5432"]`. PORT is 5432, or - when 5432 is already in use
  on the host (native Postgres, an app's own container) - the first free port from
  5433 up, stored as `PORT` in settings.conf and used everywhere (connection info,
  Help). *(Builder's call.)*
- No "access from other servers" in v1 *(builder's call)*: Docker publishes ports
  around UFW, so a public port would be protected by the password only. Help says so
  and points to an SSH tunnel for remote admin tools.
- Network: the container joins an external Docker network **`server-manager-db`**
  (the tool creates it if missing). Apps reach the database at host
  `server-manager-postgres`, port 5432, by adding to their compose file:
  `networks: { server-manager-db: { external: true } }` and listing it on their
  service. The 127.0.0.1 port stays for tools on the host and SSH tunnels.
- `env_file: postgres.env`, volume to the data folder, `healthcheck` with
  `pg_isready`.
- Memory: no limit by default (RAM Manager can set one later).

### Menu (Database)
Header: container state (running / stopped / not installed), version, data size,
last backup (time, local OK / Drive OK).
- **Status** - container, version, each database with size, users, last backups
  (only shows).
- **Install PostgreSQL** (shown when not installed) - installs Docker if missing
  (official `get.docker.com` script after a yes/no that names it; on failure show
  the manual command), writes the files above with a random 32-char superuser
  password, starts it, waits for healthy, Telegram on success.
- **Databases** - list (data picker) / Create a database / Delete a database.
  Delete requires typing the database name and always takes a backup first.
- **DB users** - list / Create a user (random password, optionally owner of a new or
  existing database; grants all on that database only) / Change password / Delete a
  user / Show connection info, shown on screen only: for apps in Docker -
  `postgresql://user:pass@server-manager-postgres:5432/db` plus the compose
  `networks:` lines to paste; for the host - `127.0.0.1:<PORT>`.
- **Backup now** - every database, or one picked.
- **Restore** - pick a backup (local list, or "From Google Drive" which downloads
  first), pick the target database (the original by default, or a new name), then
  restore (see rules below).
- **Backup schedule** - off / daily at HH:MM; keep N local (default 7) and N on Drive
  (default 30).
- **Google Drive** - install rclone (official package or install script), connect,
  test, choose the folder (default `server-manager/<hostname>/postgres`), disconnect.
- **Open psql** - interactive `psql` inside the container (Ctrl+D returns).
- **Start / Stop / Restart**, **Upgrade** (change image tag within the same major,
  pulls, recreates; a major-version upgrade is refused with an explanation, since it
  needs dump/restore).
- **Help**.

### Backup rules
- Per database: `docker exec server-manager-postgres pg_dump -Fc <db>` into a
  temp file, then move to `<db>_<YYYY-mm-dd_HHMM>.dump`; also `pg_dumpall
  --globals-only` once per run (roles), so users can be re-created on a new server.
- A backup counts only if `pg_dump` exited 0 and the file is non-empty and
  `pg_restore --list` reads it.
- Then upload with `rclone copy` to the Drive folder; verify with `rclone lsf` that
  the file is there with the same size.
- Retention is per database *(builder's call)*: a database whose backup succeeded
  gets its local files trimmed to the keep count; a failed one keeps everything. Drive
  retention runs only for files whose upload was verified; a failed upload never
  stops local retention.
- One Telegram message per run, not per file *(builder's call)*: OK (all backed up,
  Drive OK - this is the "uploaded to Google Drive" message), PARTIAL (lists what
  failed), or FAILED.
- Scheduled runs: systemd timer `server-manager-dbbackup.timer` (cron fallback, as
  Alerts do) running `server-manager.sh --db-backup`; same non-interactive path as
  `--alerts-run`.
- Disk check before a backup: if free space on the backup disk is below the size of
  the databases, fail with a clear message (and Telegram).

### Restore rules
- Always back up the target database first (if it exists) - this is the "way back".
- Restore into the original name: drop connections, drop and re-create the database,
  `pg_restore --no-owner --role=<owner>`; restore into a new name: create it and
  restore there (safe way to inspect a backup).
- Ask once with a clear yes/no naming the database and the backup date.
- New server rebuild *(builder's call)*: if the owner role in the dump does not
  exist, Restore creates it with a new random password, shows it once and saves it in
  `credentials`. The roles file (`pg_dumpall --globals-only`) is kept with each backup
  for manual use; Help explains it. The `credentials` file is not uploaded.

### Google Drive connection
The server has no browser. "Connect Google Drive" shows the exact command to run on
the admin's own computer, `rclone authorize "drive"`, and a box to paste the token
JSON it prints. The tool writes the remote `gdrive` into its own rclone.conf, then
runs a test (`rclone lsd gdrive:`). Scope: `drive` (full) is rclone's default; the
builder may choose `drive.file` if it works with the folder model - say which in Help.

### Telegram
Reuse the Alerts module's Telegram setup and its event format (`alert_event`:
emoji, host, text, time). If Telegram is not connected, skip silently (the action
itself still reports on screen). Messages:
- ✅ "Database created: <db>"
- ✅ "Database user created: <user> (database <db>)" - never the password
- ✅ "Backup OK: <n> database(s), <size> - Google Drive OK" / "... - Google Drive
  not set up"
- ✅ "Restore OK: <backup file> into <db>"
- ✅ "Uploaded to Google Drive: <file>" (one message per run, not per file)
- ❌ "Backup FAILED: <db> - <reason>", "Upload to Google Drive FAILED: <reason>",
  "Restore FAILED: ..." , "Create ... FAILED: ..."
Scheduled backups send their result even when nobody is logged in.

### Safety and project habits
- Every change logged to the audit log (`log`), without passwords.
- Passwords generated with the same generator User Management uses; never put on a
  command line visible in `ps` (pass via env / stdin to `docker exec`).
- Names checked: databases and users `^[a-z_][a-z0-9_]{0,62}$`; reserved names
  (`postgres`, `template0`, `template1`) refused.
- Uninstall is not offered in v1 (non-goal); Stop is.

### Tests
Plain bash tests in the Docker test image, like the existing suites:
- Unit: name validation, backup file naming and retention selection, compose.yml
  generation (127.0.0.1 binding by default), settings load / save, Telegram message
  text (no password in it), restore always calls backup first, failure paths
  (pg_dump fails, empty file, rclone fails) send the FAILED message and skip
  retention.
- `docker` and `rclone` are stubbed in unit tests. A separate e2e script (not in
  `tests/run.sh`) may run a real postgres container where Docker-in-Docker is
  available.

## Left to the builder
- Exact menu wording (within the menu-text rules), screen layout of Status.
- How Docker and rclone get installed on Debian/Ubuntu vs RHEL-likes (apt / dnf /
  official scripts), and the message when that fails.
- `drive` vs `drive.file` scope.
- Lock so a scheduled backup and a manual one do not run at the same time.
