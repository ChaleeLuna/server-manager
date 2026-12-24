#!/usr/bin/env bash
# Tests for lib/modules/47-deploy - run with tests/run.sh (Docker)
# docker, curl, git, tailscale, systemctl, useradd, visudo, runuser, ss, Telegram and
# the UI are replaced by recording stubs; tests redefine _<cmd>_reply to answer.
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
    for f in /src/lib/shared/*.sh /src/lib/modules/12-alerts/*.sh /src/lib/modules/20-users/users.sh \
             /src/lib/modules/45-database/*.sh /src/lib/modules/47-deploy/*.sh; do
        source "$f"
    done
    DB_DIR=$CONF_DIR/postgres DB_COMPOSE=$DB_DIR/compose.yml DB_ENV=$DB_DIR/postgres.env
    DB_CONF=$DB_DIR/settings.conf DB_CREDS=$DB_DIR/credentials DB_DATA=$T/data DB_BACKUP_DIR=$T/backups
    DP_APPS_DIR=$CONF_DIR/apps DP_SRV=$T/srv DP_RUNNER_DIR=$T/runner DP_RUNNER_HOME=$T/runner-home
    DP_SUDOERS=$T/sudoers.d/server-manager-deploy DP_CF_CONF=$CONF_DIR/cloudflare.conf
    DP_CFD_DIR=$CONF_DIR/cloudflared DP_HISTORY=$STATE_DIR/deploy-history.log
    DP_WAIT=2 DP_POLL=0
    mkdir -p "$T/sudoers.d"
    touch "$T/all.log" "$T/tg.log" "$T/ui.log"

    # stubs ------------------------------------------------------------------------
    local c
    for c in docker curl git tailscale systemctl useradd visudo runuser; do
        touch "$T/$c.log"
        eval "$c() { echo \"$c \$*\" >>\"\$T/$c.log\"; echo \"$c \$*\" >>\"\$T/all.log\"; _${c}_reply \"\$@\"; }"
        eval "_${c}_reply() { return 0; }"
    done
    ss() { local p=${2##*:}; cat "$T/ss.$p" 2>/dev/null; }
    alert_event() { echo "$1 $2" >>"$T/tg.log"; }
    tg_load() { return 0; }
    _answer() {
        [[ -f $T/answers ]] || printf '%s\n' "${ANSWERS:-}" >"$T/answers"
        local a; a=$(head -n1 "$T/answers"); sed -i 1d "$T/answers"; printf '%s' "$a"
    }
    ui_msg()   { printf 'MSG %s\n%s\n' "$1" "$2" >>"$T/ui.log"; }
    ui_text()  { echo "TEXT $1" >>"$T/ui.log"; cat >>"$T/ui.log"; }
    ui_info()  { :; }
    ui_yesno() { printf 'YESNO %s\n%s\n' "$1" "$2" >>"$T/ui.log"; [[ $(_answer) == yes ]]; }
    ui_input() { printf 'INPUT %s\n%s\n' "$1" "$2" >>"$T/ui.log"; local a; a=$(_answer); [[ $a == "<cancel>" ]] && return 1; [[ -z $a ]] && a=${3:-}; printf '%s' "$a"; }
    ui_password() { ui_input "$@"; }
    ui_menu()  { printf 'MENU %s\n' "$1" >>"$T/ui.log"; local a; a=$(_answer); [[ -n $a ]] || return 1; printf '%s' "$a"; }
    run_visible() { shift; "$@"; }
    clear() { :; }
}

# _mkapp <name> <mode> <host> <port>  - writes an app.conf
_mkapp() {
    mkdir -p "$DP_APPS_DIR/$1"
    printf 'APP_REPO=me/%s\nAPP_SERVICE=web\nAPP_PORT=%s\nAPP_MODE=%s\nAPP_HOST=%s\n' "$1" "$4" "$2" "$3" >"$DP_APPS_DIR/$1/app.conf"
}
_cf_ready_stub() { CF_TOKEN=t CF_TUNNEL_ID=t1 CF_ACCOUNT=a1; printf 'CF_TOKEN=t\nCF_TUNNEL_ID=t1\nCF_ACCOUNT=a1\n' >"$DP_CF_CONF"; }

# --- Task 1: settings, names, masking --------------------------------------------------
test_name_rules() {
    assert_true  ok    dp_valid_app shop-web
    assert_false digit dp_valid_app 1shop
    assert_false caps  dp_valid_app Shop
    assert_false dots  dp_valid_app ../x
    assert_false space dp_valid_app "a b"
    assert_false empty dp_valid_app ""
    assert_true  repo  dp_valid_repo ChaleeLuna/shop.web
    assert_false repo2 dp_valid_repo "a/b/c"
    assert_true  host  dp_valid_host shop.example.com
    assert_false host2 dp_valid_host Shop.example.com
    assert_false host3 dp_valid_host example
    assert_true  branch dp_valid_branch release/1.2
    assert_false branch2 dp_valid_branch "a;b"
    assert_true  port  dp_valid_port 3000
    assert_false port2 dp_valid_port 70000
    assert_true  path  dp_valid_path /health
    assert_false path2 dp_valid_path "health"
}
test_app_settings_roundtrip() {
    dp_app_load shop || true
    APP_NAME=shop APP_REPO=me/shop APP_SERVICE=web APP_PORT=3000 APP_MODE=public APP_HOST=shop.example.com
    dp_app_save
    APP_PORT=1; dp_app_load shop
    assert_eq 3000 "$APP_PORT" "port"; assert_eq main "$APP_BRANCH" "default branch"
    assert_eq docker-compose.prod.yml "$APP_COMPOSE" "default compose"
    assert_eq 600 "$(stat -c %a "$DP_APPS_DIR/shop/app.conf")" "mode"
    assert_eq 700 "$(stat -c %a "$DP_APPS_DIR/shop")" "dir mode"
}
test_app_load_missing_or_bad_name() {
    assert_false missing dp_app_load shop
    assert_false badname dp_app_load ../etc
}
test_app_settings_ignore_bad_values() {
    mkdir -p "$DP_APPS_DIR/shop"; printf 'APP_PORT=99999\nAPP_MODE=evil\nAPP_REPO=a;b/c\n' >"$DP_APPS_DIR/shop/app.conf"
    dp_app_load shop
    assert_eq "" "$APP_PORT" "bad port"; assert_eq none "$APP_MODE" "bad mode"; assert_eq "" "$APP_REPO" "bad repo"
}
test_list_apps() {
    _mkapp b none "" 1; _mkapp a none "" 2; mkdir -p "$DP_APPS_DIR/junk"
    assert_eq $'a\nb' "$(dp_list_apps)" "only folders with app.conf, sorted"
}
test_free_port_skips_used_and_taken() {
    echo LISTEN >"$T/ss.18000"
    mkdir -p "$DP_APPS_DIR/a"; echo APP_LOCAL_PORT=18001 >"$DP_APPS_DIR/a/app.conf"
    mkdir -p "$DP_APPS_DIR/b"; echo APP_TS_PORT=18002 >"$DP_APPS_DIR/b/app.conf"
    assert_eq 18003 "$(dp_free_port 18000)" "skips listening and app ports"
}
test_mask_replaces_env_values_literally() {
    mkdir -p "$DP_APPS_DIR/shop"; printf 'DATABASE_URL="postgresql://u:p4ss.w*rd@h/d"\nSHORT=abc\n# KEY=commentvalue\n' >"$DP_APPS_DIR/shop/.env"
    assert_eq "url=*** short=abc" "$(echo 'url=postgresql://u:p4ss.w*rd@h/d short=abc' | dp_mask shop)" "masked"
    assert_eq "line two" "$(printf 'line two\n' | dp_mask nosuchapp)" "no .env passes through"
}
test_db_name() { assert_eq shop_web "$(dp_db_name shop-web)" "dash to underscore"; }

# --- Task 2: compose override and checks ------------------------------------------------
_app() { APP_NAME=shop APP_REPO=me/shop APP_BRANCH=main APP_SERVICE=web APP_PORT=3000 APP_LOCAL_PORT=18000 APP_MODE=$1 APP_DB=${2:-} APP_COMPOSE=docker-compose.prod.yml APP_HEALTH_PATH=/ APP_HOST="" APP_TS_PORT=""; }
test_override_private() {
    _app private; local y; y=$(dp_override_text web worker)
    assert_contains "$y" 'ports: !reset ["127.0.0.1:18000:3000"]' "local port only"
    assert_not_contains "$y" server-manager-web "no web net"; assert_not_contains "$y" worker "worker untouched"
}
test_override_public_with_db() {
    _app public shop; local y; y=$(dp_override_text web worker)
    assert_contains "$y" "app-shop" "alias"; assert_contains "$y" "default: {}" "keeps default"
    assert_eq 2 "$(sed -n '/^services:/,/^networks:/p' <<<"$y" | grep -c 'server-manager-db')" "db net on both services"
    assert_contains "$y" "external: true" "external nets"
}
test_check_refuses_public_port() {
    _app private
    _docker_reply() { [[ $* == *"config --format json"* ]] && echo '{"services":{"web":{"ports":[{"target":3000,"published":"18000","host_ip":"127.0.0.1"}]},"db":{"ports":[{"target":5432,"published":"5432","host_ip":""}]}}}'; return 0; }
    assert_false refused dp_check_compose /rel
    assert_contains "$DP_REASON" "service db publishes port 5432" "reason"
}
test_check_refuses_port_without_host_ip() {
    _app private
    _docker_reply() { [[ $* == *"config --format json"* ]] && echo '{"services":{"web":{},"api":{"ports":[{"target":8080,"published":"8080"}]}}}'; return 0; }
    assert_false refused dp_check_compose /rel; assert_contains "$DP_REASON" "service api publishes port 8080" "reason"
}
test_check_refuses_host_network() {
    _app private
    _docker_reply() { [[ $* == *"config --format json"* ]] && echo '{"services":{"web":{"network_mode":"host"}}}'; return 0; }
    assert_false refused dp_check_compose /rel; assert_contains "$DP_REASON" "network_mode: host" "reason"
}
test_check_missing_service() {
    _app private
    _docker_reply() { [[ $* == *"config --format json"* ]] && echo '{"services":{"api":{}}}'; return 0; }
    assert_false refused dp_check_compose /rel; assert_contains "$DP_REASON" "service web is not in" "reason"
}
test_check_warns_relative_bind() {
    _app private
    _docker_reply() { [[ $* == *"config --format json"* ]] && echo '{"services":{"web":{"volumes":[{"type":"bind","source":"/rel/data","target":"/data"}]}}}'; return 0; }
    local out rc; out=$(dp_check_compose /rel); rc=$?; assert_eq 0 "$rc" "still ok"
    assert_contains "$out" "WARNING: web mounts /rel/data" "warned"
}
test_check_bad_compose_file() {
    _app private
    _docker_reply() { [[ $* == *"config --format json"* ]] && { echo "yaml: line 3: bad" >&2; return 1; }; return 0; }
    assert_false refused dp_check_compose /rel; assert_contains "$DP_REASON" "yaml: line 3: bad" "compose error shown"
}
test_compose_version_floor() {
    _docker_reply() { [[ $* == *"version --short"* ]] && echo 2.20.2; return 0; }
    assert_false old dp_compose_version_ok; assert_contains "$DP_REASON" "have 2.20.2" "reason"
    _docker_reply() { [[ $* == *"version --short"* ]] && echo v2.24.6; return 0; }
    assert_true new dp_compose_version_ok
    _docker_reply() { [[ $* == *"version --short"* ]] && echo 2.3.3; return 0; }
    assert_false old2 dp_compose_version_ok
}
test_compose_argv() {
    _app private; dp_compose /rel up -d
    assert_contains "$(cat "$T/docker.log")" "docker compose -p sm-shop --project-directory /rel -f /rel/docker-compose.prod.yml -f $DP_APPS_DIR/shop/compose.server.yml up -d" "argv"
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
