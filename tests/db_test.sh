#!/usr/bin/env bash
# Tests for lib/modules/45-database - run with tests/run.sh (Docker)
# docker, rclone, ss, Telegram and the UI are replaced by recording stubs.
# shellcheck disable=SC2030,SC2031,SC1090,SC1091
source /src/tests/assert.sh

setup_env() {
    T=$(mktemp -d)
    source /src/lib/core.sh
    CONF_DIR=$T/etc STATE_DIR=$T/state LOG_FILE=$T/sm.log
    mkdir -p "$CONF_DIR" "$STATE_DIR"
    register_module() { :; }
    source_module_files() { :; }
    local f
    for f in /src/lib/shared/*.sh /src/lib/modules/12-alerts/*.sh /src/lib/modules/20-users/users.sh \
             /src/lib/modules/45-database/*.sh; do
        source "$f"
    done
    CACHE_DIR=$STATE_DIR/cache
    DB_DIR=$CONF_DIR/postgres DB_COMPOSE=$CONF_DIR/postgres/compose.yml DB_ENV=$CONF_DIR/postgres/postgres.env
    DB_CONF=$CONF_DIR/postgres/settings.conf DB_CREDS=$CONF_DIR/postgres/credentials
    DB_DATA=$T/data DB_BACKUP_DIR=$T/backups DB_RCLONE_CONF=$CONF_DIR/rclone.conf
    mkdir -p "$DB_BACKUP_DIR"
    touch "$T/all.log" "$T/docker.log" "$T/sql.log" "$T/rclone.log" "$T/tg.log" "$T/ui.log"

    # stubs ------------------------------------------------------------------------
    docker() {
        echo "docker $*" >>"$T/docker.log"; echo "docker $*" >>"$T/all.log"
        local a
        for a in "$@"; do
            if [[ $a == -i ]]; then
                local in; in=$(cat); printf '%s\n' "$in" >>"$T/sql.log"; printf '%s\n' "$in" >>"$T/all.log"
                printf '%s' "$in" >"$T/last_stdin"
                break
            fi
        done
        _docker_reply "$@"
    }
    _docker_reply() { [[ -n ${DOCKER_OUT:-} ]] && printf '%s\n' "$DOCKER_OUT"; return "${DOCKER_RC:-0}"; }
    rclone() { echo "rclone $*" >>"$T/rclone.log"; _rclone_reply "$@"; }
    _rclone_reply() { [[ -n ${RCLONE_OUT:-} ]] && printf '%s\n' "$RCLONE_OUT"; return "${RCLONE_RC:-0}"; }
    ss() { local p=${2##*:}; cat "$T/ss.$p" 2>/dev/null; }
    alert_event() { echo "$1 $2" >>"$T/tg.log"; }
    tg_load() { return 1; }
    _answer() {
        [[ -f $T/answers ]] || printf '%s\n' "${ANSWERS:-}" >"$T/answers"
        local a; a=$(head -n1 "$T/answers"); sed -i 1d "$T/answers"; printf '%s' "$a"
    }
    ui_msg()   { printf 'MSG %s\n%s\n' "$1" "$2" >>"$T/ui.log"; }
    ui_text()  { echo "TEXT $1" >>"$T/ui.log"; cat >>"$T/ui.log"; }
    ui_info()  { :; }
    ui_yesno() { printf 'YESNO %s\n%s\n' "$1" "$2" >>"$T/ui.log"; [[ $(_answer) == yes ]]; }
    ui_input() { printf 'INPUT %s\n%s\n' "$1" "$2" >>"$T/ui.log"; local a; a=$(_answer); [[ -n $a ]] || return 1; printf '%s' "$a"; }
    ui_menu()  { printf 'MENU %s\n' "$1" >>"$T/ui.log"; local a; a=$(_answer); [[ -n $a ]] || return 1; printf '%s' "$a"; }
    clear() { :; }
}

# --- Task 1: settings, names, compose, port -------------------------------------------
test_name_rules() {
    assert_true  ok   db_valid_name shop_db
    assert_false caps db_valid_name Shop
    assert_false dash db_valid_name my-db
    assert_false semi db_valid_name "a;drop"
    assert_false resv db_valid_name postgres
    assert_false tmpl db_valid_name template1
    assert_false empty db_valid_name ""
    assert_false long db_valid_name "$(printf 'a%.0s' {1..64})"
}
test_settings_roundtrip() {
    db_load; DB_KEEP_LOCAL=3; db_save
    DB_KEEP_LOCAL=9; db_load
    assert_eq 3 "$DB_KEEP_LOCAL" "saved value"
    assert_eq 600 "$(stat -c %a "$DB_CONF")" "mode"
}
test_settings_ignore_bad_values() {
    mkdir -p "$DB_DIR"; printf 'DB_KEEP_LOCAL=abc\nDB_PORT=99999\nEVIL=1\n' >"$DB_CONF"
    db_load
    assert_eq 7 "$DB_KEEP_LOCAL" "bad keep ignored"
    assert_eq 5432 "$DB_PORT" "bad port ignored"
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

# --- Task 2: install, running check, Telegram -------------------------------------------
test_notify_skips_without_telegram() {
    db_notify ok "x"
    assert_false "nothing sent" test -s "$T/tg.log"
}
test_notify_sends() {
    tg_load() { return 0; }
    db_notify ok "Database created: shop"; db_notify fail "Backup FAILED: x"
    assert_contains "$(cat "$T/tg.log")" "✅ Database created: shop" "ok"
    assert_contains "$(cat "$T/tg.log")" "❌ Backup FAILED: x" "fail"
}
test_needs_running_container() {
    db_load; mkdir -p "$DB_DIR"; db_compose_text >"$DB_COMPOSE"
    DOCKER_OUT=unhealthy db_need_running; assert_eq 1 $? "refused"
    assert_contains "$(cat "$T/ui.log")" "Database > Start" "tells where"
    DOCKER_OUT=healthy db_need_running; assert_eq 0 $? "healthy is fine"
}
test_needs_install_first() {
    db_need_running; assert_eq 1 $? "not installed"
    assert_contains "$(cat "$T/ui.log")" "Install PostgreSQL" "tells where"
}
test_install_writes_secret_files() {
    tg_load() { return 0; }; DOCKER_OUT=healthy
    db_install
    assert_eq 600 "$(stat -c %a "$DB_ENV")" "env mode"
    assert_true "32-char password" grep -qE '^POSTGRES_PASSWORD=.{32}$' "$DB_ENV"
    local pw; pw=$(cut -d= -f2 "$DB_ENV")
    assert_false "password not in the log" grep -qF -- "$pw" "$T/sm.log"
    assert_false "password not in docker args" grep -qF -- "$pw" "$T/docker.log"
    assert_contains "$(cat "$T/docker.log")" "compose" "started with compose"
    assert_true "compose written" grep -q "127.0.0.1:5432:5432" "$DB_COMPOSE"
    assert_contains "$(cat "$T/tg.log")" "PostgreSQL installed" "telegram"
}
test_install_creates_network_when_missing() {
    _docker_reply() { [[ $1 == network && $2 == inspect ]] && return 1; echo healthy; }
    db_install
    assert_true "network created" grep -q "docker network create server-manager-db" "$T/docker.log"
}
test_install_failure_reports() {
    tg_load() { return 0; }; DB_WAIT=1
    _docker_reply() { [[ $1 == inspect ]] && { echo starting; return 0; }; return 0; }
    db_install; assert_eq 1 $? "failed"
    assert_contains "$(cat "$T/tg.log")" "❌" "failure sent"
}

# --- Task 3: databases, users, connection info ------------------------------------------
test_create_user_password_safe() {
    tg_load() { return 0; }
    local p; p=$(db_create_user shop shop)
    assert_eq 24 "${#p}" "password length"
    assert_false "not in docker args" grep -qF -- "$p" "$T/docker.log"
    assert_true "sent on stdin" grep -qF -- "$p" "$T/sql.log"
    assert_false "not in telegram" grep -qF -- "$p" "$T/tg.log"
    assert_false "not in the log" grep -qF -- "$p" "$T/sm.log"
    assert_contains "$(cat "$T/tg.log")" "Database user created: shop (database shop)" "telegram"
    assert_eq "shop shop $p" "$(cat "$DB_CREDS")" "credentials"
    assert_eq 600 "$(stat -c %a "$DB_CREDS")" "credentials mode"
    assert_contains "$(cat "$T/sql.log")" "CREATE DATABASE shop OWNER shop" "new db owned by the user"
}
test_create_user_on_existing_db_grants() {
    _docker_reply() { [[ $(cat "$T/last_stdin" 2>/dev/null) == *"FROM pg_database WHERE datname"* ]] && echo 1; return 0; }
    db_create_user app shop >/dev/null
    assert_contains "$(cat "$T/sql.log")" "GRANT ALL ON DATABASE shop TO app" "grant"
    assert_false "no create db" grep -q "CREATE DATABASE" "$T/sql.log"
}
test_create_db_refuses_bad_name() {
    db_create_db "a;drop"; assert_eq 1 $? "refused"
    assert_false "no sql" test -s "$T/sql.log"
}
test_create_db_telegram() {
    tg_load() { return 0; }
    db_create_db shop; assert_eq 0 $? "created"
    assert_contains "$(cat "$T/tg.log")" "✅ Database created: shop" "telegram"
}
test_create_db_failure_telegram() {
    tg_load() { return 0; }; DOCKER_RC=1
    db_create_db shop; assert_eq 1 $? "failed"
    assert_contains "$(cat "$T/tg.log")" "❌ Create database FAILED: shop" "telegram"
}
test_conn_text_has_both_ways() {
    mkdir -p "$DB_DIR"; echo "shop shop pw123" >"$DB_CREDS"; db_load; DB_PORT=5433
    local t; t=$(db_conn_text shop)
    assert_contains "$t" "postgresql://shop:pw123@server-manager-postgres:5432/shop" "docker url"
    assert_contains "$t" "postgresql://shop:pw123@127.0.0.1:5433/shop" "host url"
    assert_contains "$t" "external: true" "compose lines"
}
test_set_password_updates_credentials() {
    mkdir -p "$DB_DIR"; echo "shop shop old" >"$DB_CREDS"
    local p; p=$(db_set_password shop)
    assert_eq "shop shop $p" "$(cat "$DB_CREDS")" "updated"
    assert_contains "$(cat "$T/sql.log")" "ALTER ROLE shop" "alter"
}
test_drop_user_removes_credentials() {
    mkdir -p "$DB_DIR"; printf 'shop shop pw\nother x pw2\n' >"$DB_CREDS"
    db_drop_user shop
    assert_eq "other x pw2" "$(cat "$DB_CREDS")" "only shop removed"
    assert_contains "$(cat "$T/sql.log")" "DROP ROLE shop" "dropped"
}

test_password_is_url_safe() {
    local i p
    for i in 1 2 3 4 5 6 7 8; do
        p=$(db_new_password)
        [[ $p =~ ^[A-Za-z0-9]{24}$ ]] || _fail "not URL-safe: $p"
    done
}

# --- Task 4: backups --------------------------------------------------------------------
# fake PostgreSQL: DB_LIST databases, pg_dump writes DUMP_BYTES bytes (fails for DUMP_FAIL dbs)
_fake_pg() {
    _docker_reply() {
        local a="$*"
        case $a in
            *"pg_dump -U postgres -Fc "*)
                local d=${a##* }
                [[ " ${DUMP_FAIL:-} " == *" $d "* ]] && { echo "pg_dump: error" >&2; return 1; }
                head -c "${DUMP_BYTES:-100}" /dev/zero | tr '\0' x; return 0 ;;
            *"pg_dumpall"*) echo "CREATE ROLE shop;"; return 0 ;;
            "inspect "*) echo "${PG_STATE-healthy}"; return 0 ;;
            *"pg_restore -f /dev/null"*) return "${LIST_RC:-0}" ;;
            *" -i "*)
                case $(cat "$T/last_stdin") in
                    *"SELECT datname FROM pg_database"*) printf '%s\n' ${DB_LIST:-} ;;
                    *"pg_database_size"*) echo "${DB_SIZE_BYTES:-1000}" ;;
                esac
                return 0 ;;
        esac
        return 0
    }
    tg_load() { return 0; }
    db_load; mkdir -p "$DB_DIR"; db_compose_text >"$DB_COMPOSE"
}
_old_dumps() { local d; for d in 01 02 03; do : >"$DB_BACKUP_DIR/$1_2026-12-${d}_0300.dump"; done; }

test_backup_ok_trims_and_reports() {
    _fake_pg; DB_KEEP_LOCAL=2; DB_LIST="shop"; _old_dumps shop
    db_backup_run; assert_eq 0 $? "ok"
    assert_eq 2 "$(ls "$DB_BACKUP_DIR"/shop_*.dump | wc -l)" "kept 2"
    assert_true "newest kept" ls "$DB_BACKUP_DIR"/shop_"$(date +%F)"_*.dump
    assert_true "roles saved" ls "$DB_BACKUP_DIR"/_roles_*.sql
    assert_contains "$(cat "$T/tg.log")" "✅ Backup OK: 1 database(s)" "telegram"
    assert_contains "$(cat "$T/tg.log")" "Google Drive not set up" "drive state"
    assert_contains "$(cat "$STATE_DIR/db-last-backup")" "OK" "last backup line"
}
test_trim_does_not_touch_similar_names() {
    _fake_pg; DB_KEEP_LOCAL=1; _old_dumps shop; _old_dumps shop_old
    db_trim_local shop
    assert_eq 1 "$(ls "$DB_BACKUP_DIR"/shop_2026*.dump | wc -l)" "shop trimmed"
    assert_eq 3 "$(ls "$DB_BACKUP_DIR"/shop_old_*.dump | wc -l)" "shop_old untouched"
}
test_backup_empty_dump_is_failure() {
    _fake_pg; DB_LIST="shop"; DUMP_BYTES=0; DB_KEEP_LOCAL=1; _old_dumps shop
    db_backup_run; assert_eq 1 $? "failed"
    assert_eq 3 "$(ls "$DB_BACKUP_DIR"/shop_*.dump | wc -l)" "nothing trimmed"
    assert_contains "$(cat "$T/tg.log")" "❌ Backup FAILED" "failure sent"
    assert_false "no temp left" ls "$DB_BACKUP_DIR"/.shop_*
}
test_backup_unreadable_dump_is_failure() {
    _fake_pg; DB_LIST="shop"; LIST_RC=1
    db_backup_run; assert_eq 1 $? "failed"
    assert_false "no dump kept" ls "$DB_BACKUP_DIR"/shop_*.dump
}
test_backup_partial_trims_only_good() {
    _fake_pg; DB_LIST="a b"; DUMP_FAIL="b"; DB_KEEP_LOCAL=1; _old_dumps a; _old_dumps b
    db_backup_run; assert_eq 1 $? "not all ok"
    assert_eq 1 "$(ls "$DB_BACKUP_DIR"/a_*.dump | wc -l)" "a trimmed"
    assert_eq 3 "$(ls "$DB_BACKUP_DIR"/b_*.dump | wc -l)" "b untouched"
    assert_contains "$(cat "$T/tg.log")" "Backup PARTIAL: failed: b" "telegram"
}
test_backup_refuses_low_disk() {
    _fake_pg; DB_LIST="shop"; DB_SIZE_BYTES=999999999999999
    db_backup_run; assert_eq 1 $? "refused"
    assert_false "no dump attempted" grep -q pg_dump "$T/docker.log"
    assert_contains "$(cat "$T/tg.log")" "not enough free disk" "telegram says why"
}
test_backup_lock() {
    _fake_pg; DB_LIST="shop"
    flock "$STATE_DIR/db-backup.lock" sleep 3 & sleep 0.5
    db_backup_run; assert_eq 2 $? "refused"
    assert_contains "$(cat "$T/ui.log")" "A backup is running" "message"
    wait
}
test_backup_one_database() {
    _fake_pg; DB_LIST="a b"
    db_backup_run b
    assert_true "b dumped" ls "$DB_BACKUP_DIR"/b_*.dump
    assert_false "a not dumped" ls "$DB_BACKUP_DIR"/a_*.dump
}
test_schedule_writes_timer() {
    has_systemd() { return 0; }; systemctl() { echo "systemctl $*" >>"$T/systemctl.log"; }
    DB_UNIT_DIR=$T/units; mkdir -p "$DB_UNIT_DIR"; db_load
    db_schedule_set 03:00
    assert_true "timer" grep -q "OnCalendar=\*-\*-\* 03:00:00" "$DB_UNIT_DIR/server-manager-dbbackup.timer"
    assert_true "service runs --db-backup" grep -q -- "--db-backup" "$DB_UNIT_DIR/server-manager-dbbackup.service"
    db_load; assert_eq "03:00" "$DB_SCHEDULE" "saved"
    db_schedule_set off
    assert_false "timer removed" test -f "$DB_UNIT_DIR/server-manager-dbbackup.timer"
}
test_entry_flag_runs_backup() {
    assert_true "flag handled" grep -q -- '--db-backup' /src/server-manager.sh
}

# --- Task 5: Google Drive ---------------------------------------------------------------
_drive_on() { mkdir -p "$CONF_DIR"; printf '[gdrive]\ntype = drive\n' >"$DB_RCLONE_CONF"; }
test_drive_rejects_bad_token() {
    ANSWERS=$'no\nnot json'
    db_drive_connect; assert_eq 1 $? "refused"
    assert_false "no conf" test -f "$DB_RCLONE_CONF"
}
test_drive_connect_writes_private_conf() {
    ANSWERS=$'no\n''{"access_token":"a1","token_type":"Bearer","refresh_token":"r1","expiry":"2026-12-24T10:00:00Z"}'
    db_drive_connect; assert_eq 0 $? "connected"
    assert_eq 600 "$(stat -c %a "$DB_RCLONE_CONF")" "mode"
    assert_true "remote" grep -q '^\[gdrive\]' "$DB_RCLONE_CONF"
    assert_true "tested" grep -q "lsd gdrive:" "$T/rclone.log"
    assert_true "own config" grep -q -- "--config $DB_RCLONE_CONF" "$T/rclone.log"
}
test_drive_connect_test_fails_removes_conf() {
    ANSWERS=$'no\n''{"access_token":"a1","refresh_token":"r1"}'; RCLONE_RC=1
    db_drive_connect; assert_eq 1 $? "failed"
    assert_false "conf removed" test -f "$DB_RCLONE_CONF"
}
test_drive_connect_with_own_client() {
    ui_password() { ui_input "$@"; }
    ANSWERS=$'yes\nwrong\n12-ab.apps.googleusercontent.com \nGOCSPX-abc_DEF123\n{"access_token":"a1","refresh_token":"r1","expiry":"2099-12-24T10:00:00Z","expires_in":3599}'
    assert_true "connected" db_drive_connect; local c; c=$(cat "$DB_RCLONE_CONF")
    assert_contains "$c" "client_id = 12-ab.apps.googleusercontent.com" "id"; assert_contains "$c" "client_secret = GOCSPX-abc_DEF123" "secret"
    assert_contains "$c" 'token = {"access_token":"a1","refresh_token":"r1","expiry":"2000-01-01T00:00:00Z"}' "has to be renewed in the test"
    assert_not_contains "$(cat "$T/ui.log" "$LOG_FILE" "$T/rclone.log")" "GOCSPX-abc" "secret not shown"
}
test_drive_says_why() {
    _drive_on; db_load; echo old >>"$DB_RCLONE_CONF"
    _rclone_reply() { echo "couldn't fetch token: unauthorized_client: Unauthorized" >&2; return 1; }
    ANSWERS=$'no\n{"access_token":"a1","refresh_token":"r1"}'; assert_false "refused" db_drive_connect
    assert_contains "$(cat "$T/ui.log")" "does not belong to this token" "reason"; assert_contains "$(cat "$DB_RCLONE_CONF")" "old" "the old one stays"
    _rclone_reply() { echo 'invalid_grant: maybe token expired?' >&2; return 1; }
    assert_false "test" db_drive_test; assert_contains "$(cat "$T/ui.log")" "login has ended" "test says it"
    echo x >"$T/f.dump"; db_drive_upload "$T/f.dump"; assert_contains "$DB_DRIVE_ERROR" "login has ended" "and the backup"
}
test_drive_upload_verifies_size() {
    db_load; echo abc >"$T/f.dump"
    RCLONE_OUT="999;f.dump" db_drive_upload "$T/f.dump"; assert_eq 1 $? "size mismatch fails"
    RCLONE_OUT="4;f.dump" db_drive_upload "$T/f.dump"; assert_eq 0 $? "size match"
}
test_drive_trim_keeps_newest() {
    db_load; DB_KEEP_DRIVE=2
    _rclone_reply() { [[ $* == *"lsf -R"* ]] && printf '%s|5\n' shop_2026-12-01_0300.dump shop_2026-12-02_0300.dump shop_2026-12-03_0300.dump other_2026-12-01_0300.dump; return 0; }
    db_drive_trim
    assert_true "oldest shop deleted" grep -q "deletefile --drive-use-trash=false gdrive:$DB_DRIVE_DIR/shop_2026-12-01_0300.dump" "$T/rclone.log"
    assert_eq 1 "$(grep -c deletefile "$T/rclone.log")" "only one deleted"
}
# a folder plays Google Drive: the same calls, real files
_fake_drive() {
    _drive_on; db_load; G=$T/gdrive; DP_APPS_DIR=$CONF_DIR/apps
    mkdir -p "$G/$DB_DRIVE_DIR" "$DP_APPS_DIR/shop-web"; echo "APP_DB=shop_web" >"$DP_APPS_DIR/shop-web/app.conf"
    _rclone_reply() {
        shift 2; local c=$1 a=() x; shift
        for x in "$@"; do [[ $x == gdrive:* ]] && x=$G/${x#gdrive:}; a+=("$x"); done
        case $c in
            copyto) mkdir -p "$(dirname "${a[-1]}")"; cp "${a[-2]}" "${a[-1]}" ;;
            moveto) mkdir -p "$(dirname "${a[-1]}")"; mv -n "${a[-2]}" "${a[-1]}" ;;
            deletefile) rm "${a[-1]}" ;;
            lsf) [[ -e ${a[-1]} ]] || return 3
                 if [[ $1 == -R ]]; then find "${a[-1]}" -maxdepth 2 -type f -printf '%P|%s\n'; else stat -c '%s;x' "${a[-1]}"; fi ;;
        esac
    }
}
_on_drive() { ( cd "$G/$DB_DRIVE_DIR" && find . -type f | sed 's|^\./||' | sort | paste -sd' ' - ); }
test_drive_names() {
    _fake_drive
    assert_eq "shop-web/shop-web-2026-12-30-03-04-05.dump" "$(db_drive_path shop_web_2026-12-30_030405.dump)" "the app's name"
    assert_eq "shop_old/shop_old-2026-12-30-03-04-00.dump" "$(db_drive_path shop_old_2026-12-30_0304.dump)" "no app, old time"
    assert_eq "_roles/_roles-2026-12-30-03-04-05.sql" "$(db_drive_path _roles_2026-12-30_030405.sql)" "users"
    assert_eq "server-manager/$(hostname)/postgres" "$DB_DRIVE_DIR" "folder of this server"
}
test_drive_backup_uses_folders() {
    _fake_drive; _fake_pg; DB_LIST="shop_web"; echo old >"$G/$DB_DRIVE_DIR/shop_web_2026-12-01_0300.dump"
    db_backup_run; assert_eq 0 $? "ok"
    assert_eq "3 0" "$(_on_drive | tr ' ' '\n' | grep -cE '^(shop-web/shop-web|_roles/_roles)-[0-9]{4}(-[0-9]{2}){5}\.(dump|sql)$') $(ls -p "$G/$DB_DRIVE_DIR" | grep -vc /)" "all in folders, the old one too"
}
test_drive_both_layouts_count_together() {
    _fake_drive; local d=$G/$DB_DRIVE_DIR f; DB_KEEP_DRIVE=2; mkdir -p "$d/shop-web" "$d/shop_web" "$d/shop"
    echo 1 >"$d/shop_web_2026-12-01_0300.dump"; echo 22 >"$d/shop_web_2026-12-02_030000.dump"
    echo 333 >"$d/shop_web/shop_web-2026-12-03-03-00-00.dump"; echo 4444 >"$d/shop-web/shop-web-2026-12-04-03-00-00.dump"
    echo x >"$d/shop/shop-2026-11-01-03-00-00.dump"; echo mine >"$d/shop/notes.txt"; echo mine >"$d/holiday_2026.jpg"
    assert_eq "shop_web_2026-12-04_030000.dump shop_web_2026-12-03_030000.dump shop_web_2026-12-02_030000.dump shop_web_2026-12-01_0300.dump shop_2026-11-01_030000.dump" "$(db_drive_list | paste -sd' ' -)" "newest first, names as here"
    for f in "04_030000 4444" "03_030000 333" "02_030000 22" "01_0300 1"; do
        db_drive_get "shop_web_2026-12-${f% *}.dump" "$T/got"; assert_eq "${f#* }" "$(cat "$T/got")" "get $f"
    done
    assert_false "unknown" db_drive_get shop_web_2020-01-01_000000.dump "$T/none"
    db_drive_trim
    assert_eq "holiday_2026.jpg shop-web/shop-web-2026-12-04-03-00-00.dump shop/notes.txt shop/shop-2026-11-01-03-00-00.dump shop_web/shop_web-2026-12-03-03-00-00.dump" "$(_on_drive)" "two newest kept, other files untouched"
}
test_drive_tidy_is_safe() {
    _fake_drive; local d=$G/$DB_DRIVE_DIR; echo a >"$d/a_2026-12-01_0300.dump"; echo b >"$d/b_2026-12-02_0300.dump"; echo mine >"$d/my.txt"
    eval "_real$(declare -f _rclone_reply)"; _rclone_reply() { [[ $3 == moveto ]] && return 1; _real_rclone_reply "$@"; }
    db_drive_tidy; assert_eq 1 "$(grep -c moveto "$T/rclone.log")" "stops at the first problem"
    assert_eq "b_2026-12-02_0300.dump a_2026-12-01_0300.dump" "$(db_drive_list | paste -sd' ' -)" "still found"
    _rclone_reply() { _real_rclone_reply "$@"; }
    db_drive_tidy; assert_eq "a/a-2026-12-01-03-00-00.dump b/b-2026-12-02-03-00-00.dump my.txt" "$(_on_drive)" "moved"
    : >"$T/rclone.log"; db_drive_tidy; assert_false "nothing left to do" grep -q moveto "$T/rclone.log"
    _rclone_reply() { return 1; }; assert_false "no answer" db_drive_trim; assert_false "nothing deleted" grep -q deletefile "$T/rclone.log"
}
test_backup_with_drive_ok_message() {
    _fake_pg; DB_LIST="shop"; _drive_on
    db_drive_upload() { echo "upload $*" >>"$T/rclone.log"; return 0; }
    db_backup_run; assert_eq 0 $? "ok"
    assert_contains "$(cat "$T/tg.log")" "✅ Backup OK: 1 database(s)" "ok"
    assert_contains "$(cat "$T/tg.log")" "Google Drive OK" "drive ok"
}
test_drive_failure_keeps_local_trim() {
    _fake_pg; DB_LIST="shop"; DB_KEEP_LOCAL=1; _old_dumps shop; _drive_on
    db_drive_upload() { DB_DRIVE_ERROR="quota"; return 1; }
    db_backup_run; assert_eq 1 $? "reported as a problem"
    assert_eq 1 "$(ls "$DB_BACKUP_DIR"/shop_*.dump | wc -l)" "local still trimmed"
    assert_false "no drive delete" grep -q deletefile "$T/rclone.log"
    assert_contains "$(cat "$T/tg.log")" "❌ Backup OK: 1 database(s)" "local ok but marked"
    assert_contains "$(cat "$T/tg.log")" "Google Drive FAILED: quota" "drive failure said"
}

# --- Task 6: restore --------------------------------------------------------------------
# TARGET_EXISTS / OWNER_EXISTS = 1|0, pg_dump fails when DUMP_FAIL is set
_fake_restore() {
    _docker_reply() {
        local a="$*"
        case $a in
            *"pg_dump -U postgres -Fc "*) [[ -n ${DUMP_FAIL:-} ]] && return 1; echo dumpdata; return 0 ;;
            *"pg_restore --list"*) printf '%s\n' ';' '; Archive created at 2026-12-24' \
                                     '215; 1259 16386 TABLE public items shop' '216; 1259 16390 TABLE public orders shop'; return 0 ;;
            *"pg_restore -U postgres"*) return "${RESTORE_RC:-0}" ;;
            *" -i "*)
                case $(cat "$T/last_stdin") in
                    *"FROM pg_database WHERE datname"*) [[ ${TARGET_EXISTS:-1} == 1 ]] && echo 1 ;;
                    *"FROM pg_roles WHERE rolname"*)    [[ ${OWNER_EXISTS:-1} == 1 ]] && echo 1 ;;
                esac
                return 0 ;;
        esac
        return 0
    }
    tg_load() { return 0; }
    db_load
    echo dump >"$DB_BACKUP_DIR/shop_2026-12-01_030000.dump"
    RF="$DB_BACKUP_DIR/shop_2026-12-01_030000.dump"
}
_line() { grep -n -m1 -F -- "$1" "$T/all.log" | cut -d: -f1; }

test_restore_backs_up_first() {
    _fake_restore
    db_restore "$RF" shop; assert_eq 0 $? "restored"
    local b d; b=$(_line "pg_dump -U postgres -Fc shop"); d=$(_line "DROP DATABASE shop")
    assert_true "backup ran" test -n "$b"
    assert_true "backup before drop" test "${b:-99}" -lt "${d:-0}"
    assert_contains "$(cat "$T/tg.log")" "✅ Restore OK: shop_2026-12-01_030000.dump into shop" "telegram"
}
test_restore_aborts_if_backup_fails() {
    _fake_restore; DUMP_FAIL=1
    db_restore "$RF" shop; assert_eq 1 $? "aborted"
    assert_false "no drop" grep -q "DROP DATABASE" "$T/all.log"
    assert_contains "$(cat "$T/ui.log")" "nothing changed" "message"
}
test_restore_terminates_connections() {
    _fake_restore
    db_restore "$RF" shop
    assert_contains "$(cat "$T/sql.log")" "DROP DATABASE shop WITH (FORCE)" "apps are disconnected by the drop"
    local r d; r=$(_line "pg_restore -U postgres"); d=$(_line "DROP DATABASE shop WITH")
    assert_true "old one dropped only after the restore worked" test "${r:-99}" -lt "${d:-0}"
    assert_contains "$(cat "$T/sql.log")" "ALTER DATABASE shop_restoring RENAME TO shop" "renamed"
}
test_restore_failure_keeps_original() {
    _fake_restore; RESTORE_RC=1
    db_restore "$RF" shop; assert_eq 1 $? "failed"
    assert_false "original kept" grep -q "DROP DATABASE shop WITH" "$T/sql.log"
    assert_contains "$(cat "$T/sql.log")" "DROP DATABASE shop_restoring" "temporary removed"
    assert_contains "$(cat "$T/ui.log")" "unchanged" "says the old data is still there"
}
test_restore_new_owner_password_not_in_msgbox() {
    _fake_restore; OWNER_EXISTS=0
    db_restore "$RF" shop
    local p; p=$(awk '$1 == "shop" {print $3}' "$DB_CREDS")
    assert_false "not in a message box (argv)" grep -A3 "^MSG" "$T/ui.log" | grep -qF -- "$p"
    assert_contains "$(cat "$T/ui.log")" "TEXT Restore" "shown in a text screen"
}
test_restore_creates_missing_owner() {
    _fake_restore; OWNER_EXISTS=0
    db_restore "$RF" shop
    assert_contains "$(cat "$T/sql.log")" "CREATE ROLE shop LOGIN PASSWORD" "role created"
    assert_true "saved" grep -q "^shop shop " "$DB_CREDS"
    assert_contains "$(cat "$T/all.log")" "--role=shop" "restored as owner"
}
test_restore_new_name_no_drop() {
    _fake_restore; TARGET_EXISTS=0
    db_restore "$RF" shop_copy; assert_eq 0 $? "restored"
    assert_false "no drop" grep -q "DROP DATABASE" "$T/all.log"
    assert_false "no backup of a new db" grep -q "pg_dump -U postgres -Fc shop_copy" "$T/all.log"
    assert_contains "$(cat "$T/sql.log")" "CREATE DATABASE shop_copy_restoring OWNER shop" "created"
    assert_contains "$(cat "$T/sql.log")" "ALTER DATABASE shop_copy_restoring RENAME TO shop_copy" "renamed"
}
test_restore_failure_telegram() {
    _fake_restore; TARGET_EXISTS=0; RESTORE_RC=1
    db_restore "$RF" shop_copy; assert_eq 1 $? "failed"
    assert_contains "$(cat "$T/tg.log")" "❌ Restore FAILED: shop_copy" "telegram"
}
test_restore_from_drive_downloads() {
    _fake_restore; TARGET_EXISTS=0
    db_drive_get() { echo data >"$2"; }
    db_restore_from_drive shop_2026-12-05_030000.dump shop_new; assert_eq 0 $? "restored"
    assert_true "downloaded" test -s "$DB_BACKUP_DIR/shop_2026-12-05_030000.dump"
}

# --- Task 7: menus ----------------------------------------------------------------------
test_upgrade_refuses_major() {
    db_load; DB_IMAGE=postgres:17
    db_upgrade_to postgres:18; assert_eq 1 $? "refused"
    assert_false "nothing pulled" grep -q pull "$T/docker.log"
    assert_contains "$(cat "$T/ui.log")" "dump and restore" "explains"
}
test_upgrade_same_major() {
    db_load; DB_IMAGE=postgres:17; mkdir -p "$DB_DIR"; db_compose_text >"$DB_COMPOSE"; DOCKER_OUT=healthy
    db_upgrade_to postgres:17.4; assert_eq 0 $? "upgraded"
    assert_true "pulled" grep -q "compose.* pull" "$T/docker.log"
    assert_true "compose has new image" grep -q "image: postgres:17.4" "$DB_COMPOSE"
    db_load; assert_eq postgres:17.4 "$DB_IMAGE" "saved"
}
test_upgrade_rejects_other_images() {
    db_load; db_upgrade_to "mysql:8"; assert_eq 1 $? "refused"
}
test_delete_db_backs_up_first() {
    _fake_pg; ANSWERS="shop"
    db_delete_db_confirm shop; assert_eq 0 $? "deleted"
    local b d; b=$(_line "pg_dump -U postgres -Fc shop"); d=$(_line "DROP DATABASE shop")
    assert_true "backup before drop" test "${b:-99}" -lt "${d:-0}"
}
test_delete_db_wrong_name_keeps_it() {
    _fake_pg; ANSWERS="shopp"
    db_delete_db_confirm shop; assert_eq 1 $? "kept"
    assert_false "no drop" grep -q "DROP DATABASE" "$T/all.log"
}
test_restore_default_target_from_file_name() {
    assert_eq shop_old "$(db_dump_dbname shop_old_2026-12-01_030000.dump)" "name"
}

# --- final review fixes -------------------------------------------------------------------
test_backup_fails_when_postgres_down() {
    _fake_pg; DB_LIST="shop"; PG_STATE=""
    db_backup_run; assert_eq 1 $? "failed"
    assert_contains "$(cat "$T/tg.log")" "❌ Backup FAILED: PostgreSQL is not running" "telegram"
    assert_false "no OK" grep -q "Backup OK" "$T/tg.log"
    assert_contains "$(cat "$STATE_DIR/db-last-backup")" "FAILED" "last backup line"
}
test_backup_fails_when_listing_fails() {
    _fake_pg; db_list_dbs() { return 1; }
    db_backup_run; assert_eq 1 $? "failed"
    assert_contains "$(cat "$T/tg.log")" "❌ Backup FAILED" "telegram"
}
test_exists_helpers_refuse_bad_names() {
    db_db_exists "x'; DROP DATABASE shop; --"; assert_eq 1 $? "db"
    db_user_exists "bob's"; assert_eq 1 $? "user"
    assert_false "no sql sent" test -s "$T/sql.log"
}
test_upgrade_failed_pull_changes_nothing() {
    db_load; DB_IMAGE=postgres:17; db_save; mkdir -p "$DB_DIR"; db_compose_text >"$DB_COMPOSE"
    _docker_reply() { [[ $* == *pull* ]] && return 1; echo healthy; }
    db_upgrade_to postgres:17.99; assert_eq 1 $? "failed"
    db_load; assert_eq postgres:17 "$DB_IMAGE" "setting unchanged"
    assert_true "compose unchanged" grep -q "image: postgres:17$" "$DB_COMPOSE"
}
test_upgrade_refuses_other_variant() {
    db_load; DB_IMAGE=postgres:17
    db_upgrade_to postgres:17-alpine; assert_eq 1 $? "refused"
}
test_drive_bad_token_keeps_working_conf() {
    _drive_on; local before; before=$(cat "$DB_RCLONE_CONF")
    ANSWERS=$'no\n''{"access_token":"a1","refresh_token":"r1"}'; RCLONE_RC=1
    db_drive_connect; assert_eq 1 $? "failed"
    assert_eq "$before" "$(cat "$DB_RCLONE_CONF" 2>/dev/null)" "old connection kept"
}
test_healthcheck_uses_tcp() {
    db_load; assert_contains "$(db_compose_text)" "pg_isready -h 127.0.0.1 -U postgres" "tcp check"
}
test_user_db_not_open_to_everyone() {
    db_create_user shop shop >/dev/null
    assert_contains "$(cat "$T/sql.log")" "REVOKE CONNECT ON DATABASE shop FROM PUBLIC" "revoked"
}
test_drive_trim_skips_trash() {
    db_load; DB_KEEP_DRIVE=1
    _rclone_reply() { [[ $* == *"lsf -R"* ]] && printf '%s|5\n' a_2026-12-01_0300.dump a_2026-12-02_0300.dump; return 0; }
    db_drive_trim
    assert_true "no trash" grep -q -- "--drive-use-trash=false" "$T/rclone.log"
}

# --- small fixes after v1.1.0 -------------------------------------------------------------
test_disk_check_uses_last_backup_size() {
    _fake_pg; DB_LIST="shop"; DB_SIZE_BYTES=999999999999999
    head -c 1000 /dev/zero >"$DB_BACKUP_DIR/shop_2026-12-01_030000.dump"
    db_backup_run; assert_eq 0 $? "a small earlier backup means it fits"
}
test_backup_full_read_check() {
    _fake_pg; DB_LIST="shop"
    db_backup_run
    assert_true "whole file read" grep -q "pg_restore -f /dev/null" "$T/docker.log"
}
test_backup_busy_returns_2() {
    _fake_pg; DB_LIST="shop"
    flock "$STATE_DIR/db-backup.lock" sleep 3 & sleep 0.5
    db_backup_run; assert_eq 2 $? "busy"
    wait
}
test_restore_waits_for_no_backup() {
    _fake_restore
    flock "$STATE_DIR/db-backup.lock" sleep 3 & sleep 0.5
    db_restore "$RF" shop; assert_eq 2 $? "refused while a backup runs"
    assert_false "nothing dropped" grep -q "DROP DATABASE" "$T/sql.log"
    assert_contains "$(cat "$T/ui.log")" "A backup is running" "message"
    wait
}
test_upgrade_backup_is_quiet_and_reason_shown() {
    db_load; DB_IMAGE=postgres:17; ANSWERS=$'postgres:17.4\nyes'
    db_backup_run() { echo "quiet=${DB_QUIET:-}" >>"$T/run.log"; return 2; }
    db_upgrade
    assert_true "backup ran quietly" grep -q "quiet=1" "$T/run.log"
    assert_contains "$(cat "$T/ui.log")" "A backup is running" "reason shown"
}
test_upgrade_telegram() {
    tg_load() { return 0; }
    db_load; DB_IMAGE=postgres:17; mkdir -p "$DB_DIR"; db_compose_text >"$DB_COMPOSE"; DOCKER_OUT=healthy
    db_upgrade_to postgres:17.4
    assert_contains "$(cat "$T/tg.log")" "✅ PostgreSQL upgraded to postgres:17.4" "telegram"
}
test_compose_plugin_missing_no_get_docker() {
    curl() { echo "curl $*" >>"$T/curl.log"; }
    _docker_reply() { [[ $1 == compose ]] && return 1; return 0; }
    db_install_docker; assert_eq 1 $? "stops"
    assert_false "get.docker.com not run" test -s "$T/curl.log"
    assert_contains "$(cat "$T/ui.log")" "docker-compose-v2" "says what to install"
}
test_docker_daemon_down_message() {
    mkdir -p "$DB_DIR"; db_load; db_compose_text >"$DB_COMPOSE"
    _docker_reply() { [[ $1 == info ]] && return 1; return 0; }
    db_need_running; assert_eq 1 $? "refused"
    assert_contains "$(cat "$T/ui.log")" "systemctl start docker" "says how to start Docker"
}
test_reserved_names_refused() {
    assert_false user   db_valid_name user
    assert_false order  db_valid_name order
    assert_false public db_valid_name public
    assert_true  users  db_valid_name users
}
test_restore_from_drive_private_folder() {
    _fake_restore; TARGET_EXISTS=0; rm -rf "$DB_BACKUP_DIR"
    db_drive_get() { echo data >"$2"; }
    db_restore_from_drive shop_2026-12-05_030000.dump shop_new
    assert_eq 700 "$(stat -c %a "$DB_BACKUP_DIR")" "folder mode"
}
test_local_backups_newest_first() {
    : >"$DB_BACKUP_DIR/zeta_2026-12-01_030000.dump"; : >"$DB_BACKUP_DIR/alpha_2026-12-05_030000.dump"
    : >"$DB_BACKUP_DIR/beta_2026-12-03_030000.dump"
    assert_eq $'alpha_2026-12-05_030000.dump\nbeta_2026-12-03_030000.dump\nzeta_2026-12-01_030000.dump' \
        "$(db_local_backups)" "by date"
}
test_schedule_enable_failure_removes_units() {
    has_systemd() { return 0; }; systemctl() { [[ $1 == enable ]] && return 1; return 0; }
    DB_UNIT_DIR=$T/units; mkdir -p "$DB_UNIT_DIR"; db_load
    db_schedule_set 03:00; assert_eq 1 $? "failed"
    assert_false "timer removed" test -f "$DB_UNIT_DIR/server-manager-dbbackup.timer"
    db_load; assert_eq off "$DB_SCHEDULE" "not saved as on"
}
test_data_size() {
    mkdir -p "$DB_DATA"; head -c 2000000 /dev/zero >"$DB_DATA/f"
    assert_contains "$(db_data_size)" "M" "size shown"
}

# --- round 3: the scheduled backup waits for the lock ------------------------------------
test_scheduled_backup_fails_loudly_when_locked() {
    tg_load() { return 0; }
    ( flock 9; sleep 3 ) 9>>"$STATE_DIR/db-backup.lock" & sleep 0.3
    DB_LOCK_WAIT=1 db_backup_cli 2>/dev/null; assert_eq 1 $? "failed"
    assert_contains "$(cat "$STATE_DIR/db-last-backup" 2>/dev/null)" "FAILED could not get the Database lock" "recorded"
    assert_contains "$(cat "$T/tg.log")" "could not get the Database lock" "Telegram"
    wait
}
test_scheduled_backup_waits_by_default() {
    DB_LOCK_WAIT=""; db_with_lock() { echo "wait=${DB_LOCK_WAIT:-none}"; }
    assert_eq "wait=3600" "$(db_backup_cli)" "an hour"
}
test_menu_backup_still_gives_up_at_once() {
    ( flock 9; sleep 3 ) 9>>"$STATE_DIR/db-backup.lock" & sleep 0.3
    db_backup_run; assert_eq 2 $? "busy"
    assert_contains "$(cat "$T/ui.log")" "A backup is running" "message"
    wait
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
