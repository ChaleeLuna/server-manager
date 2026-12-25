#!/usr/bin/env bash
# Tests for lib/shared/docker.sh and lib/modules/44-docker - run with tests/run.sh (Docker)
# docker, curl, systemctl, apt-get, Telegram and the UI are replaced by recording stubs;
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
    for f in /src/lib/shared/*.sh /src/lib/modules/12-alerts/*.sh /src/lib/modules/45-database/*.sh \
             /src/lib/modules/47-deploy/*.sh /src/lib/modules/44-docker/*.sh /src/lib/modules/60-disk/*.sh; do
        [[ -f $f && $f != */module.sh ]] && source "$f"
    done
    DB_DIR=$CONF_DIR/postgres DB_COMPOSE=$DB_DIR/compose.yml
    DP_APPS_DIR=$CONF_DIR/apps DP_SRV=$T/srv DP_RUNNER_DIR=$T/runner
    touch "$T/all.log" "$T/tg.log" "$T/ui.log"

    # stubs ------------------------------------------------------------------------
    local c
    for c in docker curl systemctl apt-get; do
        touch "$T/$c.log"
        eval "$c() { echo \"$c \$*\" >>\"\$T/$c.log\"; echo \"$c \$*\" >>\"\$T/all.log\"; _${c}_reply \"\$@\"; }"
        eval "_${c}_reply() { return 0; }"
    done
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
    ui_input() { printf 'INPUT %s\n%s\n' "$1" "$2" >>"$T/ui.log"; local a; a=$(_answer); [[ $a == "<cancel>" ]] && return 1; [[ -z $a ]] && a=${3:-}; printf '%s' "$a"; }
    ui_menu()  { printf 'MENU %s\n%s\n' "$1" "$2" >>"$T/ui.log"; shift 2; printf '%s\n' "$@" >>"$T/menu.args"; local a; a=$(_answer); [[ -n $a ]] || return 1; printf '%s' "$a"; }
    ui_checklist() { printf 'CHECK %s\n%s\n' "$1" "$2" >>"$T/ui.log"; shift 2; printf '%s\n' "$@" >>"$T/check.args"; local a; a=$(_answer); [[ -n $a ]] || return 1; printf '%s' "$a"; }
    run_visible() { shift; "$@"; }
    clear() { :; }
}

# --- Task 1: shared readiness and installer ----------------------------------------------
test_state_words() {
    assert_eq ready "$(docker_state)" "all ok"
    _docker_reply() { [[ $1 == info ]] && return 1; return 0; }
    assert_eq stopped "$(docker_state)" "daemon down"
    _docker_reply() { [[ $1 == compose ]] && return 1; return 0; }
    assert_eq nocompose "$(docker_state)" "no compose"
    unset -f docker; assert_eq none "$(PATH=/nonexistent docker_state)" "no docker"
}
_no_docker() { unset -f docker; _dk_have_cmd() { return 1; }; }
test_install_failure_shows_clock_hint() {
    _no_docker
    _curl_reply() { echo "E: Release file for x is not valid yet (invalid for another 14h)"; return 1; }
    ANSWERS=yes docker_install "Database" "Database > Install PostgreSQL"; assert_eq 1 $? "failed"
    assert_contains "$(cat "$T/ui.log")" "Server Settings > Date & time > Sync ON" "clock hint"
    assert_contains "$(cat "$T/ui.log")" "then come back to: Database > Install PostgreSQL" "come back"
}
test_install_failure_shows_disk_hint() {
    _no_docker
    _curl_reply() { echo "dpkg: error: failed to write (No space left on device)"; return 1; }
    ANSWERS=yes docker_install "Docker" "Docker > Install"
    assert_contains "$(cat "$T/ui.log")" "Disk Manager > Free disk space" "disk hint"
}
test_need_stopped_says_how_to_start() {
    _docker_reply() { [[ $1 == info ]] && return 1; return 0; }
    assert_false refused docker_need "Add app" "Deploy > Apps > Add app"
    assert_contains "$(cat "$T/ui.log")" "Docker > Start Docker" "how to start"
}
test_need_none_offers_install() {
    _no_docker
    ANSWERS=no docker_need "Add app" "Deploy > Apps > Add app"; assert_eq 1 $? "refused"
    assert_contains "$(cat "$T/ui.log")" "YESNO Install Docker" "offered"
    assert_false "no download" test -s "$T/curl.log"
}

# --- Task 2: menu and header ----------------------------------------------------------------
test_header_not_installed() {
    _no_docker
    assert_contains "$(dk_header none)" "Docker is not installed." "header"
    ANSWERS=$'containers\n' dk_menu
    assert_contains "$(cat "$T/ui.log")" "Install Docker first: Docker > Install." "blocked"
}
test_header_stopped_offers_start() {
    _docker_reply() { [[ $1 == info ]] && return 1; return 0; }
    ANSWERS=$'start\n' dk_menu
    assert_contains "$(cat "$T/ui.log")" "not running" "says so"
    assert_contains "$(cat "$T/systemctl.log")" "enable --now docker" "started"
}
test_header_counts() {
    _docker_reply() { [[ $1 == ps ]] && printf 'running\nrunning\nexited\n'; return 0; }
    assert_contains "$(dk_header ready)" "2 running · 1 stopped" "counts"
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
