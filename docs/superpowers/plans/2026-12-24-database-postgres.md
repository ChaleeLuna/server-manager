# Database Menu (PostgreSQL in Docker) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A "Database" main-menu module that installs one central PostgreSQL in Docker (compose), creates databases and DB users, backs up / restores, copies backups to Google Drive with rclone, and reports each result to Telegram like Alerts do.

**Architecture:** New module `lib/modules/45-database/` split by responsibility (config + compose, SQL actions, backup, Google Drive, restore, menus). All Docker / rclone / ss calls go through the real commands so tests can replace them with bash functions. Scheduled backups reuse the Alerts timer pattern with a new entry flag `--db-backup`. Telegram goes through `alert_event` from the Alerts module.

**Tech Stack:** bash 4+, whiptail/dialog/plain UI (`lib/ui.sh`), Docker + compose plugin, `postgres:17`, rclone, systemd timer (cron fallback). Tests: plain bash in the Docker test image (`tests/run.sh`).

**Spec:** `docs/superpowers/specs/2026-12-24-database-postgres-design.md`

## Global Constraints

- English UI; fixed menus use `UI_NOTAGS=1` and "<Item> - <what it does>", max 62 chars (checked by `tests/ui_test.sh`); data pickers keep tags.
- Container `server-manager-postgres`, image `postgres:17` (tag in settings), compose project dir `/etc/server-manager/postgres`, Docker network `server-manager-db` (external), data `/var/lib/server-manager/postgres/data`, backups `/var/backups/server-manager/postgres`, rclone config `/etc/server-manager/rclone.conf`, remote name `gdrive`.
- Host port binding only `127.0.0.1:<PORT>:5432`; PORT 5432 or the first free from 5433; no public binding in v1.
- Secrets files mode 600 (postgres.env, credentials, rclone.conf). Passwords never in argv, log, audit log or Telegram text; SQL with passwords goes to `docker exec -i ... psql` on stdin.
- Names: `^[a-z_][a-z0-9_]{0,62}$`; refuse `postgres`, `template0`, `template1`.
- Keep counts: local 7, Drive 30 (defaults, editable). Drive folder default `server-manager/<hostname>/postgres`. Backups unencrypted.
- Telegram via `alert_event`; silently skipped when Telegram is not set up.
- Every change → `log` (audit log). Commits by path, ending with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Work ends at commits; no release.

## Review Focus

- **Docker not installed / compose plugin missing / container stopped** when a menu item needs it: clear message, no stack of errors. Test `test_needs_running_container` (Task 2).
- **Disk too small for a backup**: fail before dumping, FAILED message, nothing deleted. Test `test_backup_refuses_low_disk` (Task 4).
- **Restore into a database apps are connected to**: connections terminated first, else DROP fails. Test `test_restore_terminates_connections` (Task 6).
- **Two backups at once** (timer + manual): second one refuses with "a backup is running". Test `test_backup_lock` (Task 4).
- **Pasted Google Drive token that is not JSON / wrong** : refused before writing rclone.conf. Test `test_drive_rejects_bad_token` (Task 5).

---

### Task 1: Settings, names, compose file, port

**Files:**
- Create: `lib/modules/45-database/module.sh` (only `source_module_files` + `register_module "Database" "PostgreSQL in Docker: databases, users, backups" db_menu` + a placeholder `db_menu() { ui_msg "Database" "Coming soon"; }` replaced in Task 7), `lib/modules/45-database/config.sh`
- Create: `tests/db_test.sh`

**Interfaces:**
- Produces (config.sh):
  - Paths: `DB_DIR="$CONF_DIR/postgres"`, `DB_COMPOSE="$DB_DIR/compose.yml"`, `DB_ENV="$DB_DIR/postgres.env"`, `DB_CONF="$DB_DIR/settings.conf"`, `DB_CREDS="$DB_DIR/credentials"`, `DB_DATA=/var/lib/server-manager/postgres/data`, `DB_BACKUP_DIR=/var/backups/server-manager/postgres`, `DB_RCLONE_CONF="$CONF_DIR/rclone.conf"`, `DB_CT=server-manager-postgres`, `DB_NET=server-manager-db`.
  - Settings keys `DB_KEYS=(DB_IMAGE DB_PORT DB_SCHEDULE DB_KEEP_LOCAL DB_KEEP_DRIVE DB_DRIVE_DIR)`; defaults `postgres:17`, `5432`, `off`, `7`, `30`, `server-manager/$(hostname)/postgres`.
  - `db_load` (defaults, then `$DB_CONF` if present, only known keys), `db_save` (header `# server-manager database settings`, mode 600).
  - `db_valid_name <name>` → 0/1.
  - `db_free_port` → prints 5432 if not listening, else first free from 5433 (uses `ss -ltnH "sport = :$p"`; non-empty output = in use).
  - `db_compose_text` → prints compose.yml from settings.
  - `db_installed` → `[[ -f $DB_COMPOSE ]]`.
- Test harness in `tests/db_test.sh`: `setup_env` copies `/src` like `selfupdate_test.sh`, sets `CONF_DIR=$T/etc STATE_DIR=$T/state LOG_FILE=$T/sm.log`, sources core, shared/*.sh, `12-alerts/*.sh`, `20-users/users.sh`, `45-database/*.sh` (not module.sh files that call `register_module`... sourcing them is fine: define `register_module() { :; }` first), re-sets every `DB_*` path under `$T`, and stubs: `docker() { echo "docker $*" >>"$T/docker.log"; _docker_reply "$@"; }` with `_docker_reply` returning `$DOCKER_RC` (default 0) and printing `$DOCKER_OUT`; `rclone()` same with `rclone.log`/`RCLONE_RC`/`RCLONE_OUT`; `ss() { local p=${2##*:}; cat "$T/ss.$p" 2>/dev/null; }` (db_free_port calls `ss -ltnH "sport = :$p"`); `alert_event() { echo "$1 $2" >>"$T/tg.log"; }`; `ui_msg/ui_text/ui_info/ui_yesno/ui_input/ui_menu` record to `$T/ui.log` and answer from `ANSWERS` (one per line, consumed in order).

- [ ] **Step 1: Write the failing tests**

```bash
test_name_rules() {
    assert_true  ok   db_valid_name shop_db
    assert_false caps db_valid_name Shop
    assert_false dash db_valid_name my-db
    assert_false resv db_valid_name postgres
    assert_false tmpl db_valid_name template1
    assert_false long db_valid_name "$(printf 'a%.0s' {1..64})"
}
test_settings_roundtrip() {
    db_load; DB_KEEP_LOCAL=3; db_save
    DB_KEEP_LOCAL=9; db_load
    assert_eq 3 "$DB_KEEP_LOCAL" "saved value"
    assert_eq 600 "$(stat -c %a "$DB_CONF")" "mode"
}
test_compose_binds_localhost_and_network() {
    db_load; DB_PORT=5433
    local c; c=$(db_compose_text)
    assert_contains "$c" '"127.0.0.1:5433:5432"' "local port only"
    assert_contains "$c" "server-manager-db" "shared network"
    assert_contains "$c" "external: true" "network is external"
    assert_contains "$c" "container_name: server-manager-postgres" "name"
    assert_contains "$c" "image: postgres:17" "image"
    assert_contains "$c" "pg_isready" "healthcheck"
}
test_free_port_skips_used() {
    echo "LISTEN 0 0 0.0.0.0:5432" >"$T/ss.5432"
    assert_eq 5433 "$(db_free_port)" "5432 busy"
}
test_free_port_default() { assert_eq 5432 "$(db_free_port)" "free"; }
```

- [ ] **Step 2: Run** `tests/run.sh` — Expected: db tests FAIL (functions not defined); other suites pass.
- [ ] **Step 3: Implement** `config.sh` and `module.sh` per Interfaces. compose: service `postgres`, `restart: unless-stopped`, `env_file: postgres.env`, volume `$DB_DATA:/var/lib/postgresql/data`, `networks: [server-manager-db]`, top-level `networks: server-manager-db: {external: true}`, healthcheck `pg_isready -U postgres` every 10s.
- [ ] **Step 4: Run** `tests/run.sh` — Expected: all pass, incl. `test_notag_descriptions_fit`.
- [ ] **Step 5: Commit** `git commit -m "feat(database): settings, names, compose file" -- lib/modules/45-database tests/db_test.sh`

---

### Task 2: Install, start, status, Telegram helper

**Files:** Create `lib/modules/45-database/docker.sh`; test in `tests/db_test.sh`

**Interfaces:**
- Consumes: Task 1.
- Produces:
  - `db_notify <ok|fail> <text>` → `alert_event "✅"|"❌" "<text>"` only when `tg_load` succeeds; never fails the caller.
  - `db_compose <args...>` → `docker compose --project-directory "$DB_DIR" -f "$DB_COMPOSE" <args>`.
  - `db_need_docker` → 0, or `ui_msg` "Docker is not installed. Install PostgreSQL first." and 1 (also checks `docker compose version`).
  - `db_need_running` → 0 if `docker inspect -f '{{.State.Health.Status}}' $DB_CT` prints `healthy`, else `ui_msg` naming the state and pointing to "Database > Start", returns 1.
  - `db_install` → asks yes/no naming `get.docker.com` when docker is missing (runs `curl -fsSL https://get.docker.com | sh`, shows the manual command on failure); `docker network create server-manager-db` if `docker network inspect` fails; picks `DB_PORT=$(db_free_port)`; writes postgres.env (`POSTGRES_PASSWORD=<gen_password twice, 32 chars>`, 600), compose.yml, settings; `mkdir -p $DB_DATA`; `db_compose up -d`; waits up to 60 s for healthy; `db_notify ok "PostgreSQL installed (port $DB_PORT)"` or `fail`.
  - `db_start` / `db_stop` / `db_restart` → `db_compose up -d` / `stop` / `restart`, logged.
  - `db_sql [db]` → `docker exec -i $DB_CT psql -v ON_ERROR_STOP=1 -U postgres -d "${1:-postgres}" -qAt` reading SQL from stdin.
  - `db_status_text` → text for Status (state, version `SHOW server_version`, databases with `pg_size_pretty`, users, last backup line from `$STATE_DIR/db-last-backup`).

- [ ] **Step 1: Failing tests**

```bash
test_notify_skips_without_telegram() { tg_load() { return 1; }; db_notify ok "x"; assert_false sent test -s "$T/tg.log"; }
test_notify_sends()   { tg_load() { return 0; }; db_notify ok "Database created: shop"; assert_contains "$(cat "$T/tg.log")" "✅ Database created: shop" "sent"; }
test_needs_running_container() {
    DOCKER_OUT=unhealthy; db_need_running; assert_eq 1 $? "refused"
    assert_contains "$(cat "$T/ui.log")" "Database > Start" "tells where"
}
test_install_writes_secret_files() {
    tg_load() { return 0; }; ANSWERS=$'yes'; DOCKER_OUT=healthy
    db_install
    assert_eq 600 "$(stat -c %a "$DB_ENV")" "env mode"
    assert_true "has password" grep -qE '^POSTGRES_PASSWORD=.{32}$' "$DB_ENV"
    assert_false "password not logged" grep -q "$(cut -d= -f2 "$DB_ENV")" "$T/sm.log" "$T/docker.log"
    assert_contains "$(cat "$T/docker.log")" "compose" "started with compose"
    assert_contains "$(cat "$T/tg.log")" "PostgreSQL installed" "telegram"
}
```

- [ ] **Step 2: Run** `tests/run.sh` — Expected: the four FAIL.
- [ ] **Step 3: Implement** `docker.sh` per Interfaces (stub-friendly: always call `docker`, `curl`, never absolute paths).
- [ ] **Step 4: Run** `tests/run.sh` — Expected: all pass.
- [ ] **Step 5: Commit** `git commit -m "feat(database): install PostgreSQL with docker compose" -- lib/modules/45-database tests/db_test.sh`

---

### Task 3: Databases, DB users, connection info

**Files:** Create `lib/modules/45-database/sql.sh`; tests in `tests/db_test.sh`

**Interfaces:**
- Consumes: `db_sql`, `db_notify`, `db_valid_name`, `gen_password`.
- Produces:
  - `db_list_dbs` / `db_list_users` → one name per line (excluding `postgres`, templates, roles starting `pg_`).
  - `db_create_db <name> [owner]`, `db_drop_db <name>` (caller backs up first; Task 4 `db_backup_one` is used by the menu in Task 7), `db_create_user <user> [db]` → prints the generated password (24 chars), `db_set_password <user>` → prints new password, `db_drop_user <user>`.
  - SQL quoting: identifiers only after `db_valid_name`; the password literal via `format('%L')`-safe single quotes (password alphabet from `gen_password` has no quote).
  - Creating a user with a db: `CREATE ROLE u LOGIN PASSWORD '...'`; if db missing `CREATE DATABASE db OWNER u`; else `GRANT ALL ON DATABASE db TO u` + `ALTER SCHEMA public OWNER TO u` in that db.
  - `$DB_CREDS` line `user db password`, replaced on change, removed on drop; mode 600.
  - `db_conn_text <user>` → two blocks: Docker apps `postgresql://u:p@server-manager-postgres:5432/db` + the compose lines `networks:\n  server-manager-db:\n    external: true` and the service line `networks: [server-manager-db]`; host `postgresql://u:p@127.0.0.1:$DB_PORT/db`.
  - Telegram: `Database created: <db>`, `Database user created: <user> (database <db>)`, FAILED variants; never the password.

- [ ] **Step 1: Failing tests**

```bash
test_create_user_password_not_in_argv_or_telegram() {
    tg_load() { return 0; }
    local p; p=$(db_create_user shop shop)
    assert_eq 24 "${#p}" "password length"
    assert_false "not in docker args" grep -q "$p" "$T/docker.log"
    assert_false "not in telegram" grep -q "$p" "$T/tg.log"
    assert_contains "$(cat "$T/tg.log")" "Database user created: shop (database shop)" "telegram"
    assert_eq "shop shop $p" "$(cat "$DB_CREDS")" "credentials"
}
test_create_db_refuses_bad_name() { db_create_db "a;drop"; assert_eq 1 $? "refused"; assert_false "no sql" test -s "$T/docker.log"; }
test_conn_text_has_both_ways() {
    echo "shop shop pw123" >"$DB_CREDS"; DB_PORT=5433
    local t; t=$(db_conn_text shop)
    assert_contains "$t" "postgresql://shop:pw123@server-manager-postgres:5432/shop" "docker url"
    assert_contains "$t" "postgresql://shop:pw123@127.0.0.1:5433/shop" "host url"
    assert_contains "$t" "external: true" "compose lines"
}
test_drop_user_removes_credentials() { echo "shop shop pw" >"$DB_CREDS"; db_drop_user shop; assert_eq "" "$(cat "$DB_CREDS")" "removed"; }
```
(The `docker` stub must capture stdin too: `_docker_reply` appends stdin to `$T/sql.log` when called with `exec -i`; assert the password IS in `sql.log` in the first test.)

- [ ] **Step 2: Run** `tests/run.sh` — Expected: FAIL.
- [ ] **Step 3: Implement** `sql.sh`.
- [ ] **Step 4: Run** `tests/run.sh` — Expected: pass.
- [ ] **Step 5: Commit** `git commit -m "feat(database): databases, users, connection info" -- lib/modules/45-database tests/db_test.sh`

---

### Task 4: Backup (local), retention, lock, schedule, `--db-backup`

**Files:** Create `lib/modules/45-database/backup.sh`; modify `server-manager.sh` (flag), tests in `tests/db_test.sh`

**Interfaces:**
- Consumes: Tasks 1-3. Calls `db_drive_upload <file...>` and `db_drive_trim` if defined and Drive is connected (`db_drive_ready`, Task 5); before Task 5 they do not exist → backup reports "Google Drive not set up".
- Produces:
  - File names: `<db>_<YYYY-mm-dd_HHMM>.dump`, roles `_roles_<stamp>.sql`, in `$DB_BACKUP_DIR`.
  - `db_backup_one <db> [stamp]` → `docker exec $DB_CT pg_dump -U postgres -Fc <db> > tmp`; OK only if rc 0, size > 0 and `docker exec -i $DB_CT pg_restore --list` reading it succeeds; then `mv` to final name; prints path. On failure removes tmp, returns 1.
  - `db_backup_run [db]` → lock `flock -n` on `$STATE_DIR/db-backup.lock` (else "A backup is running - try again later." and 1); disk check: free KB on `$DB_BACKUP_DIR` < sum of `pg_database_size` → FAILED; dumps each db (or one), dumps roles (`pg_dumpall --globals-only`), trims local per **successful** db to `DB_KEEP_LOCAL` newest; Drive step if ready; writes `$STATE_DIR/db-last-backup` (`<date> OK|PARTIAL|FAILED <n> db, <size>, Drive: OK|FAILED|not set up`); one Telegram: `Backup OK: <n> database(s), <size> - Google Drive OK|not set up`, `Backup PARTIAL: failed: <dbs>` or `Backup FAILED: <reason>`; returns 0 only if all OK.
  - `db_trim_local <db>` → keeps newest `$DB_KEEP_LOCAL` `<db>_*.dump`.
  - Schedule: `db_schedule_set <off|HH:MM>` writes/removes `server-manager-dbbackup.{service,timer}` (`OnCalendar=*-*-* HH:MM:00`, `Persistent=true`) or `/etc/cron.d/server-manager-dbbackup`, mirrors `alerts_enable` / `alerts_disable`; saves `DB_SCHEDULE`.
  - `server-manager.sh --db-backup` → plain UI (like `--alerts-run`), `db_load; db_backup_run; exit $?`.

- [ ] **Step 1: Failing tests**

```bash
test_backup_ok_trims_and_reports() {
    tg_load() { return 0; }; db_load; DB_KEEP_LOCAL=2
    for d in 01 02 03; do : >"$DB_BACKUP_DIR/shop_2026-12-${d}_0300.dump"; done
    DB_LIST="shop"; DUMP_BYTES=100            # docker stub: pg_dump prints DUMP_BYTES bytes, list dbs prints DB_LIST
    db_backup_run
    assert_eq 2 "$(ls "$DB_BACKUP_DIR"/shop_*.dump | wc -l)" "kept 2"
    assert_contains "$(cat "$T/tg.log")" "Backup OK: 1 database(s)" "telegram"
    assert_contains "$(cat "$T/tg.log")" "Google Drive not set up" "drive state"
}
test_backup_empty_dump_is_failure() {
    tg_load() { return 0; }; DB_LIST="shop"; DUMP_BYTES=0
    for d in 01 02 03; do : >"$DB_BACKUP_DIR/shop_2026-12-${d}_0300.dump"; done
    db_backup_run; assert_eq 1 $? "failed"
    assert_eq 3 "$(ls "$DB_BACKUP_DIR"/shop_*.dump | wc -l)" "nothing trimmed"
    assert_contains "$(cat "$T/tg.log")" "❌" "failure sent"
}
test_backup_partial_trims_only_good() { :; }   # DB_LIST="a b", pg_dump fails for b only: a trimmed, b untouched, "Backup PARTIAL: failed: b"
test_backup_refuses_low_disk() { :; }          # DB_SIZE_BYTES larger than df free: FAILED, no pg_dump call in docker.log
test_backup_lock() { :; }                      # hold the lock in a background flock; second run prints "A backup is running"
test_schedule_writes_timer() { :; }            # has_systemd stubbed true, systemctl stubbed: timer file has OnCalendar=*-*-* 03:00:00
```
(Write the four `:` bodies with the assertions described in their comments.)

- [ ] **Step 2: Run** — Expected: FAIL. **Step 3: Implement.** **Step 4: Run** `tests/run.sh` — Expected: pass.
- [ ] **Step 5: Commit** `git commit -m "feat(database): backups, retention, schedule" -- lib/modules/45-database server-manager.sh tests/db_test.sh`

---

### Task 5: Google Drive (rclone)

**Files:** Create `lib/modules/45-database/drive.sh`; tests in `tests/db_test.sh`

**Interfaces:**
- Consumes: `db_load/db_save`, `db_notify`.
- Produces:
  - `db_rclone <args>` → `rclone --config "$DB_RCLONE_CONF" <args>`.
  - `db_drive_install` → `rclone` present, else yes/no then `curl -fsSL https://rclone.org/install.sh | bash`.
  - `db_drive_connect` → shows the instruction "On your own computer run: rclone authorize \"drive\"" and asks for the token JSON (`ui_input`); `db_drive_token_ok <json>` (must match `^\{.*"access_token".*"refresh_token".*\}$`) else refuse; writes `[gdrive]\ntype = drive\nscope = drive\ntoken = <json>` (600); tests with `db_rclone lsd gdrive:`; on failure removes the file.
  - `db_drive_ready` → conf exists and contains `[gdrive]`.
  - `db_drive_upload <file...>` → `db_rclone copy <file> gdrive:$DB_DRIVE_DIR`, then `db_rclone lsf --format sp gdrive:$DB_DRIVE_DIR/<name>` size equals local size; returns 0 only if all verified.
  - `db_drive_trim` → per db prefix, `lsf` sorted, delete oldest beyond `$DB_KEEP_DRIVE` (`db_rclone deletefile`).
  - `db_drive_list` / `db_drive_get <name> <dest>` for Restore.
  - `db_backup_run` (Task 4) now reports "Google Drive OK" / "Google Drive FAILED: <reason>"; Drive trim only after verified upload.

- [ ] **Step 1: Failing tests**

```bash
test_drive_rejects_bad_token() { ANSWERS='not json'; db_drive_connect; assert_eq 1 $? "refused"; assert_false "no conf" test -f "$DB_RCLONE_CONF"; }
test_drive_upload_verifies_size() {
    echo abc >"$T/f.dump"; RCLONE_OUT="999;f.dump"
    db_drive_upload "$T/f.dump"; assert_eq 1 $? "size mismatch fails"
    RCLONE_OUT="4;f.dump"; db_drive_upload "$T/f.dump"; assert_eq 0 $? "size match"
}
test_backup_with_drive_ok_message() { :; }   # drive ready + upload ok: "Backup OK ... - Google Drive OK"
test_drive_failure_keeps_local_trim() { :; } # upload fails: local trimmed, no deletefile in rclone.log, message "Google Drive FAILED"
```

- [ ] **Step 2: Run** — FAIL. **Step 3: Implement.** **Step 4: Run** `tests/run.sh` — pass.
- [ ] **Step 5: Commit** `git commit -m "feat(database): copy backups to Google Drive with rclone" -- lib/modules/45-database tests/db_test.sh`

---

### Task 6: Restore

**Files:** Create `lib/modules/45-database/restore.sh`; tests in `tests/db_test.sh`

**Interfaces:**
- Consumes: `db_backup_one`, `db_sql`, `db_drive_get`, `db_notify`, credentials helpers from Task 3.
- Produces: `db_restore <dumpfile> <target_db>`:
  1. if target exists → `db_backup_one <target>` first; failure aborts ("Could not back up <db> first - nothing changed").
  2. owner = `pg_restore --list` header owner of the dump (fallback: db name); if role missing → `CREATE ROLE` with a new password, shown once (`ui_msg`), saved to credentials.
  3. if restoring into an existing db: `SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '<db>' AND pid <> pg_backend_pid()`, `DROP DATABASE`, `CREATE DATABASE <db> OWNER <owner>`; new name: just create.
  4. `docker exec -i $DB_CT pg_restore -U postgres --no-owner --role=<owner> -d <db>` reading the file.
  5. Telegram `Restore OK: <file> into <db>` / `Restore FAILED: <db> - <reason>`.

- [ ] **Step 1: Failing tests**

```bash
test_restore_backs_up_first() { :; }           # existing target: pg_dump of target appears in docker.log BEFORE DROP DATABASE in sql.log
test_restore_aborts_if_backup_fails() { :; }   # pg_dump fails: no DROP in sql.log, return 1, message "nothing changed"
test_restore_terminates_connections() { :; }   # sql.log has pg_terminate_backend before DROP DATABASE
test_restore_creates_missing_owner() { :; }    # owner role absent: CREATE ROLE in sql.log, credentials line added
test_restore_new_name_no_drop() { :; }         # target new: no DROP in sql.log
```
(Write each body with the assertions in its comment; the docker stub orders entries in one combined log so "before" can be checked with `grep -n`.)

- [ ] **Step 2: Run** — FAIL. **Step 3: Implement.** **Step 4: Run** `tests/run.sh` — pass.
- [ ] **Step 5: Commit** `git commit -m "feat(database): restore with a backup taken first" -- lib/modules/45-database tests/db_test.sh`

---

### Task 7: Menus, Help, psql, upgrade

**Files:** Create `lib/modules/45-database/menu.sh`, `lib/modules/45-database/help.sh`; modify `module.sh` (drop placeholder); tests in `tests/ui_test.sh` and `tests/db_test.sh`

**Interfaces:**
- Consumes: everything above.
- Produces: `db_menu` and sub-menus, all `UI_NOTAGS=1` except pickers:
  - Main (header: state, version, port, data size, last backup line): Status, Install PostgreSQL (only when not installed), Databases, DB users, Backup now, Restore, Backup schedule, Google Drive, Open psql, Start / Stop / Restart, Upgrade, Help.
  - Databases: List / Create a database / Delete a database (type the name to confirm; `db_backup_one` first).
  - DB users: Create a user / Change password / Delete a user / Show connection info (pickers for user/db keep tags).
  - Backup now: All databases / One database. Restore: From this server / From Google Drive → picker → target: "Same name (replaces it, backup first)" / "New name".
  - Backup schedule: Off / Daily at 03:00 / Other time / Keep counts.
  - Google Drive: Install rclone / Connect / Test / Folder / Disconnect.
  - `db_upgrade` → only same major (`postgres:17.x` → `postgres:17.y` or `17`); other majors refused with "needs dump and restore - see Help"; `docker compose pull && up -d`.
  - Open psql → `docker exec -it $DB_CT psql -U postgres` (clears screen, Ctrl+D returns).
  - Help text: sections: what it is; connect an app in docker compose (network lines); port is local only, use SSH tunnel; backups and Drive (`rclone authorize "drive"`); restore; new server rebuild (roles file); upgrade.

- [ ] **Step 1: Failing tests**

```bash
# tests/ui_test.sh
test_notags_database() {
    local m=/src/lib/modules/45-database
    assert_notags $m/menu.sh "Database" "Databases" "DB users" "Backup now" "Restore" "Backup schedule" "Google Drive"
}
# tests/db_test.sh
test_upgrade_refuses_major() { db_load; DB_IMAGE=postgres:17; db_upgrade_to postgres:18; assert_eq 1 $? "refused"; assert_false pulled grep -q pull "$T/docker.log"; }
test_delete_db_backs_up_first() { :; }   # ANSWERS gives the db name: pg_dump before DROP
```
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** (`db_upgrade_to <image>` holds the version rule; the menu asks for the tag).
- [ ] **Step 4: Run** `tests/run.sh` — pass, incl. `test_notag_descriptions_fit` and `test_breadcrumbs_match_items`.
- [ ] **Step 5: Real screen** — in the test image under tmux 80x24 with whiptail: open Database; Expected: menu shows, no line cut (`..`), "Install PostgreSQL" present.
- [ ] **Step 6: Commit** `git commit -m "feat(database): Database menu and help" -- lib/modules/45-database tests`

---

### Task 8 (manual, needs a real Docker host): end-to-end

`tests/e2e_database.sh` (not in `tests/run.sh`): on a Linux host with Docker, install into a temp CONF_DIR, create db + user, insert a row via `psql`, backup, drop the table, restore, row is back; `docker compose down` and remove temp data. Run it once on a real server or VM before release; record the result in the ledger. If no Docker host is available, ledger a ruling and tell the owner.
