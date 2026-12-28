#!/usr/bin/env bash
# Tests for lib/modules/12-alerts (container alerts, disk forecast, restore test,
# morning report) - run with tests/run.sh (Docker)
# docker, systemctl, timeout, Telegram and the UI are replaced by recording stubs;
# tests redefine _<cmd>_reply to answer.
# shellcheck disable=SC2030,SC2031,SC1090,SC1091,SC2034
source /src/tests/assert.sh

setup_env() {
    T=$(mktemp -d)
    source /src/lib/core.sh
    CONF_DIR=$T/etc STATE_DIR=$T/state LOG_FILE=$T/sm.log
    mkdir -p "$CONF_DIR" "$STATE_DIR"
    register_module() { :; }
    source_module_files() { :; }
    local f
    for f in /src/lib/shared/*.sh /src/lib/modules/12-alerts/*.sh /src/lib/modules/44-docker/*.sh \
             /src/lib/modules/45-database/*.sh /src/lib/modules/47-deploy/*.sh \
             /src/lib/modules/48-backup/*.sh /src/lib/modules/60-disk/*.sh; do
        [[ -f $f && $f != */module.sh ]] && source "$f"
    done
    [[ -f /src/lib/modules/12-alerts/module.sh ]] && source /src/lib/modules/12-alerts/module.sh
    CACHE_DIR=$STATE_DIR/cache
    AL_CONF=$CONF_DIR/alerts.conf AL_STATE=$STATE_DIR/alerts
    TG_CONF=$CONF_DIR/telegram.conf
    DB_DIR=$CONF_DIR/postgres DB_COMPOSE=$DB_DIR/compose.yml DB_CONF=$DB_DIR/settings.conf
    DB_BACKUP_DIR=$T/backups
    DP_APPS_DIR=$CONF_DIR/apps DP_SRV=$T/srv DP_RUNNER_DIR=$T/runner
    SB_DIR=$T/sb SB_CONF=$CONF_DIR/backup.conf SB_KEY=$CONF_DIR/backup.key
    BASE_DIR=/src
    mkdir -p "$AL_STATE/active" "$DB_BACKUP_DIR"
    touch "$T/all.log" "$T/tg.log" "$T/ui.log"

    # stubs ------------------------------------------------------------------------
    local c
    for c in systemctl timeout; do
        touch "$T/$c.log"
        eval "$c() { echo \"$c \$*\" >>\"\$T/$c.log\"; echo \"$c \$*\" >>\"\$T/all.log\"; _${c}_reply \"\$@\"; }"
        eval "_${c}_reply() { return 0; }"
    done
    touch "$T/docker.log"
    docker() {
        echo "docker $*" >>"$T/docker.log"; echo "docker $*" >>"$T/all.log"
        local a
        for a in "$@"; do
            if [[ $a == -i ]]; then
                local in; in=$(cat); printf '%s\n' "$in" >>"$T/stdin.log"; printf '%s' "$in" >"$T/last_stdin"
                break
            fi
        done
        _docker_reply "$@"
    }
    _docker_reply() { return 0; }
    tg_send() { printf '%s\n' "$1" >>"$T/tg.log"; return 0; }
    tg_load() { return 0; }
    _al_host() { echo host; }
    _answer() {
        [[ -f $T/answers ]] || printf '%s\n' "${ANSWERS:-}" >"$T/answers"
        local a; a=$(head -n1 "$T/answers"); sed -i 1d "$T/answers"; printf '%s' "$a"
    }
    ui_msg()   { printf 'MSG %s\n%s\n' "$1" "$2" >>"$T/ui.log"; }
    ui_text()  { echo "TEXT $1" >>"$T/ui.log"; cat >>"$T/ui.log"; }
    ui_info()  { :; }
    ui_yesno() { printf 'YESNO %s\n%s\n' "$1" "$2" >>"$T/ui.log"; [[ $(_answer) == yes ]]; }
    ui_input() { printf 'INPUT %s\n%s\n' "$1" "$2" >>"$T/ui.log"; local a; a=$(_answer); [[ $a == "<cancel>" ]] && return 1; [[ -z $a ]] && a=${3:-}; printf '%s' "$a"; }
    ui_menu()  { printf 'MENU %s\n%s\n' "$1" "$2" >>"$T/ui.log"; shift 2; printf '%s\n' "$@" >>"$T/menu.args"; local a; a=$(_answer); [[ -n $a && $a != "<cancel>" ]] || return 1; printf '%s' "$a"; }
    ui_checklist() { printf 'CHECK %s\n%s\n' "$1" "$2" >>"$T/ui.log"; shift 2; printf '%s\n' "$@" >>"$T/check.args"; local a; a=$(_answer); [[ -n $a ]] || return 1; printf '%s' "$a"; }
    run_visible() { shift; "$@"; }
    clear() { :; }
}

# _only <A_KEY...>  - every alert off but the named ones (saved)
_only() {
    alerts_load
    local k
    for k in "${AL_KEYS[@]}"; do [[ $k == A_* ]] && printf -v "$k" 0; done
    for k in "$@"; do printf -v "$k" 1; done
    DAILY_REPORT="" RESTORE_TEST=off
    alerts_save
}

# --- Task 1: settings --------------------------------------------------------------------
test_new_settings_defaults() {
    alerts_load
    assert_eq 1 "$A_DOCKER" "docker on"; assert_eq 1 "$A_FORECAST" "forecast on"
    assert_eq 14 "$FORECAST_DAYS" "days"; assert_eq "Sun 05:00" "$RESTORE_TEST" "restore test"
}
test_new_settings_validated() {
    printf 'FORECAST_DAYS=0\nRESTORE_TEST=Sunday 5\nA_DOCKER=0\n' >"$AL_CONF"; alerts_load
    assert_eq 14 "$FORECAST_DAYS" "0 refused"; assert_eq "Sun 05:00" "$RESTORE_TEST" "bad day refused"; assert_eq 0 "$A_DOCKER" "read"
    printf 'FORECAST_DAYS=365\nRESTORE_TEST=off\n' >"$AL_CONF"; alerts_load
    assert_eq 365 "$FORECAST_DAYS" "365 ok"; assert_eq off "$RESTORE_TEST" "off ok"
    printf 'FORECAST_DAYS=366\nRESTORE_TEST=Wed 23:59\n' >"$AL_CONF"; alerts_load
    assert_eq 14 "$FORECAST_DAYS" "366 refused"; assert_eq "Wed 23:59" "$RESTORE_TEST" "Wed ok"
}
test_settings_saved_round_trip() {
    alerts_load; RESTORE_TEST="Mon 03:15"; alerts_save; RESTORE_TEST=x; alerts_load
    assert_eq "Mon 03:15" "$RESTORE_TEST" "value with a space survives"
}
test_check_on_new_keys() {
    alerts_load; A_DISK=1 A_FORECAST=0 A_DOCKER=1
    assert_false "forecast key is not a disk key" _al_check_on disk-forecast-_
    assert_true "disk key" _al_check_on disk-_
    assert_true "ct key" _al_check_on ct-down-web
    assert_true "docker-down" _al_check_on docker-down
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
