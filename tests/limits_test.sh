#!/usr/bin/env bash
# Tests for the CPU and RAM limits of apps (47-deploy/limits.sh) - run with tests/run.sh (Docker).
# The stubs and helpers are those of sites_test.sh and deploy_test.sh; their tests run there.
# shellcheck disable=SC2030,SC2031,SC1090,SC1091,SC2034,SC2329
source /src/tests/sites_test.sh
unset -f $(declare -F | awk '$3 ~ /^test_/ {print $3}')

_lim() { sed -n 's/^APP_LIMIT=//p' "$DP_APPS_DIR/shop/app.conf"; }
_upd() { sed -n 's/^docker update //p' "$T/docker.log"; }

# _run_limited [repo services as JSON]  - shop (web + backend) runs on a server with 4 GB and 4
# cores. HAS = "<memory> <nano cpus>" its containers have now, USE = what docker stats says
_run_limited() {
    _mkapp shop none "" 8080; dp_app_load shop; _prev_release
    ram_kb() { echo 4194304; }; cores() { echo 4; }
    REPO=${1:-'{"web":{},"backend":{}}'} HAS="0 0" USE="100MiB / 4GiB|3.00%" UPDATE_ERR=""
    _docker_reply() {
        case "$*" in
            *"config --services"*) jq -r 'keys[]' <<<"$REPO" ;;
            *"config --format json"*) echo "{\"services\":$REPO}" ;;
            "ps "*Label*) printf 'aaa|web\nbbb|backend\n' ;;
            "ps "*) echo bbb ;;
            "inspect "*) echo "$HAS" ;;
            "stats "*) printf 'aaa|10MiB / 4GiB|0.10%%\nbbb|%s\n' "$USE" ;;
            "update "*) [[ -z $UPDATE_ERR ]] || { echo "$UPDATE_ERR" >&2; return 1; } ;;
        esac; return 0; }
}

# --- settings ---------------------------------------------------------------------------
test_limit_values() {
    local v
    for v in 6m 512m 2g; do assert_true "ram $v" dp_valid_ram "$v"; done
    for v in "" 5m 0g 512 1.5g 512M 012m -1m '1g;x' 99999999999g; do assert_false "ram $v" dp_valid_ram "$v"; done
    for v in 0.01 0.5 1 1.25 16; do assert_true "cpu $v" dp_valid_cpu "$v"; done
    for v in "" 0 0.0 0.00 .5 1. 0.125 08 -1 1x 9999; do assert_false "cpu $v" dp_valid_cpu "$v"; done
}
test_limits_roundtrip() {
    _mkapp shop none "" 8080; dp_app_load shop
    dp_limit_set web 256m ""; dp_limit_set backend 512m 0.5; dp_limit_set job "" 1; dp_limit_set web 1g 2; dp_limit_set job "" ""
    dp_app_save; APP_LIMITS=(); dp_app_load shop
    assert_eq $'web|1g|2\nbackend|512m|0.5' "$(printf '%s\n' "${APP_LIMITS[@]}")" "saved, replaced, removed"
    assert_eq "backend|512m|0.5" "$(dp_limit_line backend)" "one"; assert_false none dp_limit_line job
}
test_limits_bad_lines_ignored() {
    _mkapp shop none "" 8080
    printf 'APP_LIMIT=%s\n' 'web|1x|' 'web|512m|99x' '../x|512m|' 'a b|512m|' 'web||' 'web|512m' 'web|512m|1|2' 'db||0.5' >>"$DP_APPS_DIR/shop/app.conf"
    dp_app_load shop; assert_eq "db||0.5" "$(printf '%s\n' "${APP_LIMITS[@]}")" "only the good one"
}
test_limits_do_not_leak() {
    _mkapp shop none "" 8080; echo 'APP_LIMIT=web|512m|' >>"$DP_APPS_DIR/shop/app.conf"; _mkapp blog none "" 80
    dp_app_load shop; dp_app_load blog; assert_eq 0 "${#APP_LIMITS[@]}" "another app"
    dp_app_save; assert_not_contains "$(cat "$DP_APPS_DIR/blog/app.conf")" APP_LIMIT "no line"
}

# --- the override -------------------------------------------------------------------------
test_override_writes_limits() {
    _app private; cores() { echo 4; }
    APP_LIMITS=('web|512m|0.5' 'worker|1g|' 'job||2' 'gone|1g|1'); DP_NONET=job
    assert_eq '# written by server-manager on every deploy - do not edit
services:
  web:
    ports: !override ["127.0.0.1:18000:3000"]
    mem_limit: 512m
    memswap_limit: 512m
    cpus: 0.5
    deploy: { resources: { limits: { memory: 512m, cpus: "0.5" } } }
  worker:
    mem_limit: 1g
    memswap_limit: 1g
    deploy: { resources: { limits: { memory: 1g } } }
  job:
    cpus: 2
    deploy: { resources: { limits: { cpus: "2" } } }' "$(dp_override_text web worker job other)" "only services that are there"
}
test_override_cpu_fits_a_smaller_server() {
    _app private; cores() { echo 2; }; APP_LIMITS=('web||8')
    assert_contains "$(dp_override_text web)" $'cpus: 2\n' "clamped"; assert_eq "web||8" "${APP_LIMITS[*]}" "the setting stays"
}
test_deploy_and_rollback_keep_limits() {
    _deployable shop; cores() { echo 4; }; _prev_release; echo 'APP_LIMIT=web|512m|' >>"$DP_APPS_DIR/shop/app.conf"
    assert_true deploy dp_deploy shop >/dev/null
    assert_contains "$(cat "$DP_APPS_DIR/shop/compose.server.yml")" "mem_limit: 512m" "deploy"
    rm "$DP_APPS_DIR/shop/compose.server.yml"; assert_true rollback dp_rollback shop 20260101-000000-1111111 >/dev/null
    assert_contains "$(cat "$DP_APPS_DIR/shop/compose.server.yml")" "mem_limit: 512m" "rollback"
    assert_eq "web|512m|" "$(_lim)" "setting"
}

# --- changing a limit -----------------------------------------------------------------------
test_change_counts_at_once() {
    _run_limited
    assert_true ok dp_limit_change shop backend 512m 0.5
    assert_eq "--memory 512m --memory-swap 512m --cpus 0.5 bbb" "$(_upd)" "live"
    assert_eq "backend|512m|0.5" "$(_lim)" "saved"
    assert_contains "$(_block backend "$(cat "$DP_APPS_DIR/shop/compose.server.yml")")" "mem_limit: 512m" "override"
    assert_not_contains "$(cat "$T/docker.log")" " up -d" "no restart"
}
test_change_one_value_leaves_the_other() {
    _run_limited; assert_true ok dp_limit_change shop backend "" 2
    assert_eq "--cpus 2 bbb" "$(_upd)" "memory was never limited"
}
test_change_refused_by_docker_is_not_saved() {
    _run_limited; UPDATE_ERR="Error response from daemon: no luck"
    assert_false refused dp_limit_change shop backend 512m ""
    assert_contains "$DP_REASON" "no luck" "why"; assert_eq "" "$(_lim)" "not saved"
}
test_change_refuses_bad_values() {
    _run_limited
    assert_false ram dp_limit_change shop backend 1x ""; assert_false cpu dp_limit_change shop backend "" 5
    assert_contains "$DP_REASON" "4" "says how many cores"; assert_eq "" "$(_upd)$(_lim)" "nothing done"
}
test_remove_goes_back_to_the_server_size() {
    _run_limited; echo 'APP_LIMIT=backend|512m|0.5' >>"$DP_APPS_DIR/shop/app.conf"; HAS="536870912 500000000"
    assert_true ok dp_limit_change shop backend "" ""
    assert_eq "--memory 4294967296 --memory-swap 8589934592 --cpus 4 bbb" "$(_upd)" "lifted"
    assert_eq "" "$(_lim)" "forgotten"
}
test_remove_goes_back_to_the_repos_limit() {
    _run_limited '{"web":{},"backend":{"deploy":{"resources":{"limits":{"memory":"314572800","cpus":2}}}}}'; HAS="1 1"
    assert_true ok dp_limit_change shop backend "" ""
    assert_eq "--memory 314572800 --memory-swap 629145600 --cpus 2 bbb" "$(_upd)" "deploy form"
    : >"$T/docker.log"; REPO='{"backend":{"mem_limit":"314572800","memswap_limit":"314572800","cpus":1.5}}'
    assert_true ok dp_limit_change shop backend "" ""
    assert_eq "--memory 314572800 --memory-swap 314572800 --cpus 1.5 bbb" "$(_upd)" "short form"
}
test_remove_when_nothing_is_limited() {
    _run_limited; assert_true ok dp_limit_change shop backend "" ""; assert_eq "" "$(_upd)" "nothing to do"
}
test_change_without_container_only_saves() {
    _run_limited; assert_true ok eval '_docker_reply() { :; }; dp_limit_change shop backend 512m ""'
    assert_eq "" "$(_upd)" "no update"; assert_eq "backend|512m|" "$(_lim)" "saved"
}
test_change_waits_for_no_deploy() {
    _run_limited; DP_MODE_LOCK_WAIT=0
    ( flock 9; sleep 3 ) 9>"$STATE_DIR/deploy-shop.lock" & sleep 0.5
    assert_false busy dp_limit_change shop backend 512m ""
    assert_contains "$DP_REASON" "a deploy of shop is running" "why"; wait
}

# --- the menu ---------------------------------------------------------------------------------
# keeps the items of each menu too
_log_items() { ui_menu() { printf 'MENU %s\n%s\n' "$1" "$2" >>"$T/ui.log"; printf 'ITEM %s\n' "${@:3}" >>"$T/ui.log"; local a; a=$(_answer); [[ -n $a ]] || return 1; printf '%s' "$a"; }; }
test_menu_sets_a_limit() {
    _run_limited; _log_items; ANSWERS=$'limits\nbackend\n512m\n0.5'; dp_edit_app shop >/dev/null
    assert_eq "backend|512m|0.5" "$(_lim)" "saved"
    local u; u=$(cat "$T/ui.log")
    assert_contains "$u" "no limit, uses 100M, CPU 3.00%" "before"; assert_contains "$u" "RAM 512m, CPU 0.5, uses 100M" "after"
    assert_not_contains "$u" YESNO "nothing to warn about"; assert_not_contains "$u" "ITEM 8g" "more than the server has"
}
test_menu_shows_the_repos_limit() {
    _run_limited '{"backend":{"mem_limit":"314572800"}}'; _log_items; ANSWERS=limits; dp_edit_app shop >/dev/null
    assert_contains "$(cat "$T/ui.log")" "RAM 300M (repo), uses" "said"
}
test_menu_none_removes() {
    _run_limited; echo 'APP_LIMIT=backend|512m|0.5' >>"$DP_APPS_DIR/shop/app.conf"
    ANSWERS=$'limits\nbackend\nnone\n0.5'; dp_edit_app shop >/dev/null
    assert_eq "backend||0.5" "$(_lim)" "only the CPU is left"
}
test_menu_typed_values_are_checked() {
    _run_limited; ANSWERS=$'limits\nbackend\n...\n1.5g\n...\n768M\n...\n9\n...\n1.5'; dp_edit_app shop >/dev/null
    assert_eq "backend|768m|1.5" "$(_lim)" "asked again, capital M is fine"
}
test_menu_warns_below_use() {
    _run_limited; USE="1.5GiB / 4GiB|3.00%"; ANSWERS=$'limits\nbackend\n512m\nnone\nno'; dp_edit_app shop >/dev/null
    assert_contains "$(cat "$T/ui.log")" "backend uses 1.5G now" "warned"; assert_eq "" "$(_lim)$(_upd)" "no = nothing changed"
}
test_menu_warns_when_all_apps_want_more_than_the_server() {
    _run_limited; _mkapp blog none "" 80; printf 'APP_LIMIT=web|2g|\nAPP_LIMIT=api|1g|\n' >>"$DP_APPS_DIR/blog/app.conf"
    echo 'APP_LIMIT=backend|512m|' >>"$DP_APPS_DIR/shop/app.conf"
    ANSWERS=$'limits\nbackend\n1g\nnone'; dp_edit_app shop >/dev/null
    assert_not_contains "$(cat "$T/ui.log")" YESNO "4 of 4 GB: fits, its old value is not counted"; assert_eq "backend|1g|" "$(_lim)" "saved"
    rm "$T/answers"; ANSWERS=$'limits\nbackend\n2g\nnone\nyes'; dp_edit_app shop >/dev/null
    assert_contains "$(cat "$T/ui.log")" "All apps together may then use 5.0G, this server has 4.0G" "warned"
    assert_eq "backend|2g|" "$(_lim)" "yes = done"
}
test_menu_lists_a_limit_of_a_service_that_left() {
    _run_limited; echo 'APP_LIMIT=old|1g|' >>"$DP_APPS_DIR/shop/app.conf"
    _log_items; ANSWERS=$'limits\nold\nnone\nnone'; dp_edit_app shop >/dev/null
    assert_contains "$(cat "$T/ui.log")" "RAM 1g, not in the running version" "said"; assert_eq "" "$(_lim)" "can be removed"
}
test_menu_before_the_first_deploy() {
    _mkapp shop none "" 8080; ANSWERS=limits; dp_edit_app shop >/dev/null
    assert_contains "$(cat "$T/ui.log")" "after the first deploy" "said"
}
test_menu_shows_a_failure() {
    _run_limited; UPDATE_ERR="no luck"; ANSWERS=$'limits\nbackend\n512m\nnone'; dp_edit_app shop >/dev/null
    assert_contains "$(cat "$T/ui.log")" "no luck" "shown"
}
test_use_in_bytes() {
    assert_eq "1610612736 524288 1000 12" "$(_dp_bytes 1.5GiB) $(_dp_bytes 512KiB) $(_dp_bytes 1kB) $(_dp_bytes 12B)" "units"
    assert_eq 0 "$(_dp_bytes --)" "not running"
}
test_help_and_ram_menu_name_the_menu() {
    assert_contains "$(dp_help_text)" "CPU and RAM limits" "help"
    source /src/lib/modules/70-ram/ram.sh
    _docker_reply() { case $1 in stats) printf 'a\tsm-shop-web-1\t1MiB / 1GiB\n' ;; esac; return 0; }; ram_kb() { echo 4194304; }; run() { "$@"; }
    ANSWERS=$'sm-shop-web-1\n512M'; docker_limits
    assert_contains "$(cat "$T/ui.log")" "Edit app > CPU and RAM limits" "how to keep it"
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
