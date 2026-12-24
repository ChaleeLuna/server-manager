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

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
