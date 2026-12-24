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

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
