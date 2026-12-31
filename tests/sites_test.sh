#!/usr/bin/env bash
# Tests for apps with several frontends (47-deploy) - run with tests/run.sh (Docker).
# The stubs and helpers are those of deploy_test.sh; its tests run there, not here.
# shellcheck disable=SC2030,SC2031,SC1090,SC1091,SC2034,SC2329
source /src/tests/deploy_test.sh
unset -f $(declare -F | awk '$3 ~ /^test_/ {print $3}')

# _two <web mode> <web host> <web ts> <admin mode> <admin host> <admin ts>  - app shop: web + admin
_two() {
    mkdir -p "$DP_APPS_DIR/shop"
    printf 'APP_REPO=me/shop\nAPP_SERVICE=web\nAPP_PORT=8080\nAPP_MODE=%s\nAPP_HOST=%s\nAPP_TS_PORT=%s\nAPP_LOCAL_PORT=18000\nAPP_HEALTH_PATH=/api/health\nAPP_SITE=admin|8080|%s|%s|%s|18001|/api/health\n' \
        "$1" "$2" "$3" "$4" "$5" "$6" >"$DP_APPS_DIR/shop/app.conf"
    dp_app_load shop
}

# --- settings ---------------------------------------------------------------------------
test_sites_roundtrip() {
    _two public shop.example.com "" private "" 8443
    dp_app_save; APP_SITES=(); dp_app_load shop
    assert_eq "admin|8080|private||8443|18001|/api/health" "${APP_SITES[*]}" "line"
    assert_eq "web admin" "$(dp_site_list | cut -d'|' -f1 | xargs)" "main first"
    assert_eq "web|8080|public|shop.example.com||18000|/api/health" "$(dp_site_list | head -n1)" "main as a line"
}
test_sites_bad_line_ignored() {
    _two none "" "" none "" ""
    local l; for l in 'a|8080|evil|||18001|/' 'a|99999|none|||18001|/' '../x|8080|none|||18001|/' 'a|8080|none||18001|/' \
        'a|8080|none|||18001|/|x' 'a|8080|public|BAD||18001|/' 'web|8080|none|||18009|/' 'admin|8080|public|||18009|/'; do
        echo "APP_SITE=$l" >>"$DP_APPS_DIR/shop/app.conf"
    done
    dp_app_load shop
    assert_eq "admin|8080|none|||18001|/api/health" "$(printf '%s\n' "${APP_SITES[@]}")" "only the good one"
}
test_sites_old_conf_unchanged() {
    _two none "" "" none "" ""; _mkapp blog none "" 3000; dp_app_load blog
    assert_eq 0 "${#APP_SITES[@]}" "nothing left of the app before"
    dp_app_save; assert_not_contains "$(cat "$DP_APPS_DIR/blog/app.conf")" APP_SITE "no line"
}
test_site_set_and_del() {
    _two public shop.example.com "" none "" ""
    dp_site_set 'admin|8080|private||8443|18001|/'; dp_site_set 'docs|8080|none|||18002|/'; dp_site_set 'web|8080|none|||18000|/'
    assert_eq "admin|8080|private||8443|18001|/ docs|8080|none|||18002|/" "${APP_SITES[*]}" "replaced and added"
    assert_eq "none//" "$APP_MODE/$APP_HOST$APP_HEALTH_PATH" "main"
    dp_site_del admin; assert_eq "docs|8080|none|||18002|/" "${APP_SITES[*]}" "removed"
    assert_false "bad line" dp_site_set 'x|1|evil|||2|/'
}
test_site_use() {
    _two public shop.example.com "" private "" 8443
    assert_eq "admin private 8443 18001 web" "$(dp_site_use admin; echo "$APP_SERVICE $APP_MODE $APP_HOST$APP_TS_PORT $APP_LOCAL_PORT ${APP_SITES[0]%%|*}")" "admin, web is among the others"
    assert_eq "web public" "$(dp_site_use web; echo "$APP_SERVICE $APP_MODE")" "main"
    assert_false unknown dp_site_use nope
}
test_site_alias() {
    _two none "" "" none "" ""
    assert_eq "app-shop app-shop.admin.internal" "$(dp_site_alias web) $(dp_site_alias admin)" "names"
}
test_free_port_sees_sites() {
    _two private "" 8443 private "" 8444
    dp_app_defaults; assert_eq "8445 18002" "$(dp_free_port 8443) $(dp_free_port 18000)" "saved"
    rm -r "$DP_APPS_DIR/shop"; APP_TS_PORT=8443 APP_LOCAL_PORT=18000 APP_SITES=('admin|8080|private||8444|18001|/')
    assert_eq "8445 18002" "$(dp_free_port 8443) $(dp_free_port 18000)" "not saved yet"
}
test_host_free_sees_sites() {
    dp_cf_zone_for() { return 0; }
    _two public shop.example.com "" public admin.example.com ""
    assert_false "admin's, asked for web" _dp_host_free admin.example.com
    assert_true "its own" _dp_host_free shop.example.com
    assert_false "web's, asked for admin" eval '( dp_site_use admin; _dp_host_free shop.example.com )'
    assert_true "admin's own" eval '( dp_site_use admin; _dp_host_free admin.example.com )'
    _mkapp blog none "" 3000; dp_app_load blog
    assert_false "another app's further frontend" _dp_host_free admin.example.com
    assert_contains "$(cat "$T/ui.log")" "admin.example.com is already used by shop" "says by whom"
}
test_website_port_sees_sites() {
    source /src/lib/modules/87-website/service.sh; _two private "" 8443 private "" 8444
    assert_eq "the app shop" "$(_wb_port_user 8444)" "further frontend"
}

# --- labels, override, routes --------------------------------------------------------------
# _release <service=label ...>  - what docker compose says about the release (no "=" = no label)
_release() {
    REL_JSON=$(printf '%s\n' "$@" | jq -R -c 'split("=") | {key: .[0], value: (if .[1] then {labels: {"server-manager.frontend": .[1]}} else {} end)}' | jq -s -c '{services: from_entries}')
    REL_SVCS=$(printf '%s\n' "${@%%=*}")
    _docker_reply() { case "$*" in *"version --short"*) echo 2.29.1 ;; *"config --services"*) echo "$REL_SVCS" ;; *"config --format json"*) echo "$REL_JSON" ;; esac; return 0; }
}
_override() { dp_write_override /rel && cat "$DP_APPS_DIR/shop/compose.server.yml"; }
_block() { awk -v s="  $1:" '$0 == s {p = 1; print; next} /^  [^ ]/ || /^[^ ]/ {p = 0} p' <<<"$2"; }

test_override_two_frontends() {
    _two public shop.example.com "" private "" 8443; _release web=8080/api/health admin=8080/api/health backend
    local y; y=$(_override)
    assert_eq '  web:
    ports: !override ["127.0.0.1:18000:8080"]
    environment: { FRONTEND_ACCESS: "public" }
    networks:
      default: {}
      server-manager-web:
        aliases: [app-shop]' "$(_block web "$y")" "web"
    assert_eq '  admin:
    ports: !override ["127.0.0.1:18001:8080"]
    environment: { FRONTEND_ACCESS: "private" }' "$(_block admin "$y")" "admin: no tunnel network"
    assert_not_contains "$y" backend "backend untouched"
}
test_override_public_site_alias() {
    _two none "" "" public admin.example.com ""; _release web=8080/ admin=8080/
    local y; y=$(_override)
    assert_contains "$(_block admin "$y")" "aliases: [app-shop.admin.internal]" "alias"
    assert_not_contains "$(_block web "$y")" server-manager-web "web is none"
    assert_contains "$(_block web "$y")" 'FRONTEND_ACCESS: "none"' "none is said"
    assert_contains "$y" $'networks:\n  server-manager-web:\n    external: true' "network"
}
test_override_without_labels_unchanged() {
    _app public shop; DP_NONET=job
    assert_eq '# written by server-manager on every deploy - do not edit
services:
  web:
    ports: !override ["127.0.0.1:18000:3000"]
    networks:
      default: {}
      server-manager-web:
        aliases: [app-shop]
      server-manager-db: {}
  worker:
    networks:
      default: {}
      server-manager-db: {}
networks:
  server-manager-web:
    external: true
  server-manager-db:
    external: true' "$(dp_override_text web worker job)" "public with database"
    _app private; DP_NONET=""; mkdir -p "$DP_APPS_DIR/shop"; _release web worker
    assert_eq '# written by server-manager on every deploy - do not edit
services:
  web:
    ports: !override ["127.0.0.1:18000:3000"]' "$(_override)" "private"
    assert_false "settings not touched" test -e "$DP_APPS_DIR/shop/app.conf"
}
test_override_skips_absent_site() {
    _two none "" "" private "" 8443; _release web=8080/
    assert_not_contains "$(_override)" admin "not in this release"
}
test_sync_new_site_is_none() {
    _two public shop.example.com "" none "" ""; _release web=8080/ admin=3000/ok docs=8080/
    dp_sites_sync /rel
    assert_eq "web admin docs|docs|" "$DP_SITES_HERE|$DP_SITES_NEW|$DP_SITES_GONE" "found"
    dp_app_load shop
    assert_eq "admin|3000|none|||18001|/ok docs|8080|none|||18002|/" "${APP_SITES[*]}" "saved, with the labels' port and path"
    assert_eq "public /" "$APP_MODE $APP_HEALTH_PATH" "main keeps its mode, takes the label's path"
}
test_sync_gone_site_is_kept_and_named() {
    _two none "" "" private "" 8443; _release web=8080/
    dp_sites_sync /rel; assert_eq "web|admin" "$DP_SITES_HERE|$DP_SITES_GONE" "named"
    dp_app_load shop; assert_eq "admin" "${APP_SITES[0]%%|*}" "still saved"
    REL_JSON=""; dp_sites_sync /rel; assert_eq "" "$DP_SITES_GONE" "a compose error removes nothing"
}
test_sync_refuses_bad_label() {
    local l; for l in abc 8080 99999/ '80 80/'; do
        _two none "" "" none "" ""; _release web=8080/ "admin=$l"
        assert_false "label $l" dp_sites_sync /rel; assert_contains "$DP_REASON" "service admin: the label server-manager.frontend" "why"
        assert_false "nothing written" dp_write_override /rel
    done
    _release web=8080/ Admin_X=8080/; assert_false "name" dp_sites_sync /rel; assert_contains "$DP_REASON" Admin_X "which"
}
test_ingress_lists_public_sites() {
    _two public shop.example.com "" public admin.example.com ""
    dp_site_set 'docs|8080|private||8443|18002|/'; dp_site_set 'old|8080|none|||18003|/'; dp_app_save
    assert_eq "shop.example.com>http://app-shop:8080 admin.example.com>http://app-shop.admin.internal:8080" \
        "$(dp_cf_ingress_json | jq -r '.config.ingress[] | select(.hostname) | "\(.hostname)>\(.service)"' | xargs)" "routes"
}
test_disconnect_removes_every_record() {
    _cf_ready_stub; _two public shop.example.com "" public admin.example.com ""
    dp_cf_dns_del() { echo "$1" >>"$T/calls"; }; dp_cf_disconnect no
    assert_eq "shop.example.com admin.example.com" "$(xargs <"$T/calls")" "both"
}

# --- deploy -----------------------------------------------------------------------------------
# _deploy_two <the six of _two>  - shop can be deployed; its release has web and admin
_deploy_two() {
    _deployable shop; _two "$@"; _release web=8080/api/health admin=8080/api/health
    dp_ts_serve_on() { tailscale serve on "$1"; }
}
_line() { grep -nF -- "$1" "$T/all.log" | head -n1 | cut -d: -f1; }

test_health_asks_every_frontend() {
    _two none "" "" none "" ""; _release web=8080/ admin=8080/ok; dp_sites_sync /rel
    _docker_reply() { [[ $1 == ps ]] && printf 'web|running|Up 3 seconds\nadmin|running|Up 3 seconds\n'; return 0; }
    _curl_reply() { [[ $* == *:18001/* ]] && printf 500 || printf 200; }
    assert_false fails dp_health_wait /rel
    assert_eq "admin: no answer on port 18001/ok" "$DP_BAD_SERVICE: $DP_REASON" "which one"
    _curl_reply() { printf 200; }; assert_true "all answer" dp_health_wait /rel
}
test_deploy_new_frontend_stays_offline() {
    _deployable shop; _mkapp shop none "" 8080; echo APP_LOCAL_PORT=18000 >>"$DP_APPS_DIR/shop/app.conf"
    _release web=8080/ admin=8080/
    assert_true ok dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "shop: new frontend admin. Nobody can open it yet" "told"
    assert_contains "$(cat "$T/tg.log")" "Edit app" "where to choose"
    assert_eq "" "$(cat "$T/tailscale.log" "$T/curl.log")" "no address made"
    assert_contains "$(cat "$DP_APPS_DIR/shop/app.conf")" "APP_SITE=admin|8080|none|||18001|/" "saved"
}
test_deploy_new_frontend_told_after_a_failed_try() {
    _deployable shop; _two none "" "" none "" ""; _prev_release
    _docker_reply() { case "$*" in *"version --short"*) echo 2.29.1 ;; *"config --services"*) printf 'web\nadmin\n' ;;
        *1111111*"config --format json"*) echo '{"services":{"web":{"labels":{"server-manager.frontend":"8080/"}}}}' ;;
        *"config --format json"*) echo '{"services":{"web":{"labels":{"server-manager.frontend":"8080/"}},"admin":{"labels":{"server-manager.frontend":"8080/"}}}}' ;; esac; return 0; }
    assert_true ok dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "new frontend admin" "not in the version before, saved by the failed deploy"
    : >"$T/tg.log"; assert_true again dp_deploy shop
}
test_deploy_gone_frontend_goes_offline_after_health() {
    _deploy_two private "" 8443 private "" 8444; _prev_release; _release web=8080/
    assert_true ok dp_deploy shop
    assert_true "after the new version runs" test "$(_line "serve --https=8444 off")" -gt "$(_line " up -d")"
    assert_not_contains "$(cat "$DP_APPS_DIR/shop/app.conf")" APP_SITE "line gone"
}
test_deploy_gone_frontend_is_kept_when_cloudflare_refuses() {
    _deploy_two none "" "" public admin.example.com ""; _prev_release; _release web=8080/; _cf_ready_stub
    _curl_reply() { echo '{"success":false,"errors":[{"message":"Invalid API Token"}]}'; }
    dp_deploy shop
    assert_contains "$(cat "$DP_APPS_DIR/shop/app.conf")" "APP_SITE=admin|8080|public|admin.example.com" "the next deploy tries again"
    assert_contains "$(cat "$T/tg.log")" "Invalid API Token" "told"
}
test_deploy_failed_keeps_gone_frontend() {
    _deploy_two private "" 8443 private "" 8444; _prev_release; _release web=8080/
    dp_health_wait() { [[ $1 == *1111111 ]] && return 0; DP_REASON=broken; return 1; }
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$DP_APPS_DIR/shop/app.conf")" "APP_SITE=admin|8080|private||8444" "line"
    assert_not_contains "$(cat "$T/tailscale.log")" off "address"
}
test_deploy_reads_mode_under_lock() {
    _deploy_two private "" 8443 private "" 8444
    _dp_locked() { shift; sed -i 's/^APP_SITE=.*/APP_SITE=admin|8080|none|||18001|\//' "$DP_APPS_DIR/shop/app.conf"; ( "$@" ); }
    assert_true ok dp_deploy shop
    assert_contains "$(_block admin "$(cat "$DP_APPS_DIR/shop/compose.server.yml")")" 'FRONTEND_ACCESS: "none"' "the mode chosen meanwhile"
    assert_not_contains "$(cat "$T/tailscale.log")" "on 8444" "not online"
}
test_deploy_message_lists_addresses() {
    _tailscale_reply() { [[ $1 == status ]] && echo '{"Self":{"DNSName":"srv.ts.net."}}'; return 0; }
    _deploy_two public shop.example.com "" private "" 8444; _cf_ready_stub; _dns_reply t1.cfargotunnel.com
    assert_true ok dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" $'Deploy OK: shop abcdef1 (main)\nweb public https://shop.example.com\nadmin private https://srv.ts.net:8444' "both"
    assert_contains "$(cat "$DP_HISTORY")" $'\tOK\thttps://shop.example.com' "history: the main one"
    assert_contains "$(cat "$T/tailscale.log")" "on 8444" "admin online"
    : >"$T/tg.log"; rm -rf "$DP_SRV/shop"; _deployable shop
    assert_true ok dp_deploy shop; assert_eq "✅ Deploy OK: shop abcdef1 (main) - https://srv.ts.net:8443" "$(cat "$T/tg.log")" "one frontend: as before"
}
test_deploy_online_failure_names_the_frontend() {
    _deploy_two none "" "" private "" 8444; dp_ts_serve_on() { DP_REASON="no https"; return 1; }
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" $':8444\nBut going online FAILED: admin: no https' "on its own line"
}
test_online_tries_all() {
    _two private "" 8443 private "" 8444
    dp_ts_serve_on() { echo "$1" >>"$T/calls"; [[ $1 != 8443 ]] || { DP_REASON="no https"; return 1; }; }
    assert_false fails dp_online
    assert_eq "8443 8444" "$(xargs <"$T/calls")" "both tried"; assert_eq "web: no https" "$DP_REASON" "which"
}
test_rollback_older_release_without_admin() {
    _two private "" 8443 private "" 8444; _release web=8080/
    mkdir -p "$DP_SRV/shop/releases/20260101-000000-1111111" "$DP_SRV/shop/releases/20260102-000000-2222222"
    dp_set_current "$DP_SRV/shop/releases/20260102-000000-2222222"
    _docker_reply() { case "$*" in ps*) echo 'web|running|Up 3 seconds' ;; *"config --services"*) echo web ;; *"config --format json"*) echo "$REL_JSON" ;; esac; return 0; }
    _curl_reply() { printf 200; }
    assert_true ok dp_rollback shop 20260101-000000-1111111
    assert_not_contains "$(cat "$T/curl.log")" 18001 "admin not asked"
    assert_contains "$(cat "$DP_APPS_DIR/shop/app.conf")" "APP_SITE=admin|8080|private||8444" "kept for the way back"
}
test_remove_app_takes_all_offline() {
    _two public shop.example.com "" private "" 8444; dp_runner_remove() { :; }
    dp_offline() { echo "offline $*" >>"$T/calls"; }
    ANSWERS=yes; dp_remove_app shop
    assert_eq $'offline public shop.example.com \noffline private  8444' "$(cat "$T/calls")" "both"
    assert_contains "$(cat "$T/docker.log")" "rm -f server-manager-quick-shop.admin" "its test link too"
}

# --- changing a mode ------------------------------------------------------------------------
# _running_two <the six of _two>  - shop runs with both, Cloudflare is connected
_running_two() {
    _two "$@"; _prev_release; _release web=8080/ admin=8080/; _cf_ready_stub; _dns_reply ""
    dp_health_wait() { echo "health" >>"$T/all.log"; [[ ${HEALTH:-ok} == ok ]] || { DP_REASON=broken; return 1; }; }
}
_saved() { sed -n 's/^APP_SITE=//p' "$DP_APPS_DIR/shop/app.conf"; }

test_mode_private_to_public_order() {
    _running_two none "" "" private "" 8444
    assert_true ok dp_site_change_mode shop admin public admin.example.com ""
    local off up ok put; off=$(_line "serve --https=8444 off") up=$(_line " up -d") ok=$(_line health) put=$(_line "-X PUT")
    assert_true "off < up < healthy < route ($off $up $ok $put)" eval "(( $off < $up && $up < $ok && $ok < $put ))"
    assert_eq "admin|8080|public|admin.example.com||18001|/" "$(_saved)" "saved"
    assert_contains "$(_block admin "$(cat "$DP_APPS_DIR/shop/compose.server.yml")")" 'FRONTEND_ACCESS: "public"' "restarted as public"
}
test_mode_cloudflare_refuses_keeps_public() {
    _running_two none "" "" public admin.example.com ""
    _curl_reply() { echo '{"success":false,"errors":[{"message":"Invalid API Token"}]}'; }
    assert_false refused dp_site_change_mode shop admin private "" 8444
    assert_contains "$DP_REASON" "Invalid API Token" "the reason reaches the caller"
    assert_contains "$(_saved)" "admin|8080|public|admin.example.com" "still public"
    assert_not_contains "$(cat "$T/docker.log")" " up -d" "not restarted"
    assert_not_contains "$(cat "$T/tailscale.log")" "--bg" "no private address"
}
test_mode_restart_fails_stays_offline() {
    _running_two none "" "" private "" 8444; HEALTH=bad
    assert_false fails dp_site_change_mode shop admin public admin.example.com ""
    assert_contains "$DP_REASON" broken "why"; assert_eq "admin|8080|none|||18001|/" "$(_saved)" "nobody can open it"
    assert_eq "" "$(cat "$T/curl.log")" "no Cloudflare call"
    assert_contains "$(_block admin "$(cat "$DP_APPS_DIR/shop/compose.server.yml")")" 'FRONTEND_ACCESS: "none"' "closed inside too"
}
test_mode_leaving_public_stops_quick_link() {
    _running_two public "" "" public "" ""
    assert_true ok dp_site_change_mode shop admin private "" 8444
    assert_contains "$(cat "$T/docker.log")" "rm -f server-manager-quick-shop.admin" "admin's"
    assert_not_contains "$(cat "$T/docker.log")" $'rm -f server-manager-quick-shop\n' "not web's"
    assert_true "before the restart" test "$(_line "rm -f server-manager-quick-shop.admin")" -lt "$(_line " up -d")"
    assert_true ok dp_site_change_mode shop web none "" ""
    assert_contains "$(cat "$T/docker.log")" $'rm -f server-manager-quick-shop\n' "web's"
}
test_mode_other_frontend_untouched() {
    _running_two public shop.example.com "" private "" 8444; _release web=8080/api/health admin=8080/
    dp_app_save; local before; before=$(grep -v '^APP_SITE=' "$DP_APPS_DIR/shop/app.conf")
    assert_true ok dp_site_change_mode shop admin none "" ""
    assert_eq "$before" "$(grep -v '^APP_SITE=' "$DP_APPS_DIR/shop/app.conf")" "web's settings"
    assert_not_contains "$(cat "$T/curl.log")" DELETE "web's record"
}
test_mode_before_the_first_deploy_only_saves() {
    _two none "" "" none "" ""
    assert_true ok dp_site_change_mode shop admin private "" 8444
    assert_contains "$(_saved)" "admin|8080|private||8444" "saved"; assert_eq "" "$(cat "$T/docker.log" "$T/tailscale.log")" "nothing started"
}
test_mode_waits_for_no_deploy() {
    _running_two none "" "" none "" ""; DP_MODE_LOCK_WAIT=0; mkdir -p "$STATE_DIR"
    ( flock 9; sleep 3 ) 9>"$STATE_DIR/deploy-shop.lock" & sleep 0.5
    assert_false busy dp_site_change_mode shop admin private "" 8444
    assert_contains "$DP_REASON" "a deploy of shop is running" "why"; wait
}

# --- screens ----------------------------------------------------------------------------------
_tailnet() { dp_ts_installed() { return 0; }; _tailscale_reply() { [[ $1 == status ]] && echo '{"Self":{"DNSName":"srv.ts.net."}}'; return 0; }; }

test_create_multi_asks_each_mode() {
    _gh_stub; _tailnet; _cf_ready_stub; dp_cf_zone_for() { echo z1; }
    ANSWERS=$'shop\nghp_T\nmulti\npublic\nshop.example.com\nprivate\nno\nyes'
    dp_create_app >"$T/out"; assert_eq 0 $? "ok"
    dp_app_load shop
    assert_eq $'web|8080|public|shop.example.com||18000|/api/health\nadmin|8080|private||8443|18001|/api/health' "$(dp_site_list)" "saved"
    assert_contains "$(_gh_log)" "POST /repos/ChaleeLuna/web-app-template-multi/generate" "template"
    assert_contains "$(cat "$T/ui.log")" "How should people reach shop - admin?" "asked by name"
    assert_contains "$(cat "$T/ui.log")" $'Create it now?\nGitHub repo: me/shop (private), from ChaleeLuna/web-app-template-multi\nweb public https://shop.example.com\nadmin private https://srv.ts.net:8443' "summary"
    assert_contains "$(cat "$T/ui.log")" $'shop is online:\nweb public https://shop.example.com' "the end"
}
test_create_multi_two_private_ports() {
    _gh_stub; _tailnet; ANSWERS=$'shop\nghp_T\nmulti\nprivate\nprivate\nno\nyes'
    dp_create_app >"$T/out"; dp_app_load shop
    assert_eq "8443 18000 8444 18001" "$(dp_site_list | awk -F'|' '{print $5, $6}' | xargs)" "all different"
}
test_create_multi_second_hostname_must_differ() {
    _gh_stub; _cf_ready_stub; dp_cf_zone_for() { echo z1; }
    ANSWERS=$'shop\nghp_T\nmulti\npublic\nshop.example.com\npublic\nshop.example.com\nadmin.example.com\nno\nyes'
    dp_create_app >"$T/out"; dp_app_load shop
    assert_eq "shop.example.com admin.example.com" "$(dp_site_list | cut -d'|' -f4 | xargs)" "asked again"
    assert_contains "$(cat "$T/ui.log")" "already used by another frontend" "why"
}
test_create_single_template_same_questions() {
    _gh_stub; ANSWERS=$'shop\nghp_T\nfastapi\nnone\nno\nyes'; dp_create_app >"$T/out"
    assert_contains "$(cat "$T/ui.log")" "How should people reach shop?" "text as before"
    assert_eq 1 "$(grep -c '^MENU Mode' "$T/ui.log")" "one mode"
    assert_contains "$(cat "$T/ui.log")" $'(private), from ChaleeLuna/web-app-template\nAddress:     http://127.0.0.1:18000 (this server only)\nDatabase:    none' "summary as before"
}
test_create_multi_private_needs_tailnet() {
    _gh_stub; dp_ts_installed() { return 0; }; dp_ts_dnsname() { return 1; }
    ANSWERS=$'shop\nghp_T\nmulti\nnone\nprivate'; dp_create_app; assert_eq 1 $? "stops"
    assert_contains "$(cat "$T/ui.log")" "Tailscale > Log in" "what to do"; assert_not_contains "$(_gh_log)" POST "nothing made"
}
test_create_multi_test_link_for_the_public_one() {
    _gh_stub; dp_quick_start() { echo "quick $*" >>"$T/calls"; echo https://x.trycloudflare.com; }
    ANSWERS=$'shop\nghp_T\nmulti\nnone\npublic\nno\nyes\nyes'; dp_create_app >"$T/out"
    assert_contains "$(cat "$T/calls")" "quick shop admin" "admin has no domain yet"
}
test_add_from_template_asks_kind_without_token() {
    dp_runner_install() { :; }; ANSWERS=$'\nme/shop\nmulti\nnone\nnone\nno\nTOK'
    dp_add_from_template; dp_app_load shop
    assert_eq "web admin" "$(dp_site_list | cut -d'|' -f1 | xargs)" "both"; assert_eq 18001 "$(dp_site_line admin | cut -d'|' -f6)" "own port"
}
test_add_from_template_knows_kind_with_token() {
    _gh_stub; echo ChaleeLuna/web-app-template-multi >"$T/repo"; dp_gh_repos() { DP_GH_REPOS=$'me/shop\tprivate\t2026-01-01\tChaleeLuna/web-app-template-multi'; }
    ANSWERS=$'ghp_T\nme/shop\nnone\nnone\nno'; dp_add_from_template >"$T/out"; dp_app_load shop
    assert_eq "web admin" "$(dp_site_list | cut -d'|' -f1 | xargs)" "both"
    assert_not_contains "$(cat "$T/ui.log")" "Which template" "not asked"
}
test_edit_mode_picks_frontend() {
    _running_two none "" "" private "" 8444; _tailnet
    dp_site_change_mode() { echo "change $*" >>"$T/calls"; [[ $3 != none ]] || { DP_REASON="no luck"; return 1; }; }
    ANSWERS=$'mode\nadmin\npublic\nadmin.example.com\nmode\nweb\nnone'; dp_edit_app shop >"$T/out"
    assert_eq $'change shop admin public admin.example.com \nchange shop web none  ' "$(cat "$T/calls")" "the chosen one"
    assert_contains "$(cat "$T/ui.log")" "no luck" "a failure is shown"
    assert_contains "$(cat "$T/ui.log")" "admin private https://srv.ts.net:8444" "addresses in the header"
}
test_edit_service_is_up_to_the_labels() {
    _running_two none "" "" none "" ""; ANSWERS=$'service\nhealth'; dp_edit_app shop
    assert_eq 2 "$(grep -c 'server-manager.frontend' "$T/ui.log")" "said for both"
}
test_edit_mode_of_a_single_labelled_frontend() {
    _running_two none "" "" none "" ""; dp_site_del admin; dp_app_save; _release web=8080/; _tailnet
    dp_site_change_mode() { echo "change $*" >>"$T/calls"; }
    ANSWERS=$'mode\nprivate'; dp_edit_app shop >"$T/out"
    assert_eq "change shop web private  8443" "$(cat "$T/calls")" "restarted too, not asked which"
}
test_quick_link_picks_public_frontend() {
    _two none "" "" public "" ""
    _docker_reply() { [[ $1 == logs ]] && echo "https://blue-cat-12.trycloudflare.com"; return 0; }
    ANSWERS=$'quick\nshop'; dp_cf_menu
    assert_contains "$(cat "$T/docker.log")" "--name server-manager-quick-shop.admin" "own container"
    assert_contains "$(cat "$T/docker.log")" "--url http://app-shop.admin.internal:8080" "the public one, not asked"
}
test_quick_link_refuses_private() {
    _two private "" 8443 none "" ""; ANSWERS=$'quick\nshop'; dp_cf_menu
    assert_contains "$(cat "$T/ui.log")" "is not in public mode" "why"; assert_not_contains "$(cat "$T/docker.log")" "run -d" "nothing started"
}
test_quick_stop_stops_all_of_the_app() {
    _two public "" "" public "" ""; ANSWERS=$'stopquick\nshop'; dp_cf_menu
    assert_contains "$(cat "$T/docker.log")" $'rm -f server-manager-quick-shop\n' "web"; assert_contains "$(cat "$T/docker.log")" "rm -f server-manager-quick-shop.admin" "admin"
}
test_reachable_checks_every_address() {
    _tailnet; _two private "" 8443 private "" 8444; _dp_poll_sleep() { :; }
    _curl_reply() { [[ $* != *:8444* ]]; }; assert_false "admin does not answer" dp_reachable
    _curl_reply() { return 0; }; assert_true "both answer" dp_reachable
}

# --- status, website, backup, help --------------------------------------------------------------
# _cts <service:state ...>  - containers of shop
_cts() { local x; for x in "$@"; do printf 'sm-shop-%s-1|%s|false|1|false||unless-stopped|sm-shop|%s|img\n' "${x%:*}" "${x#*:}" "${x%:*}"; done; }

test_status_lists_frontends() {
    _tailnet; _running_two public shop.example.com "" private "" 8444; _dns_reply ""
    local t; t=$(dp_status_text shop)
    assert_contains "$t" $'Address    : web public https://shop.example.com\n             admin private https://srv.ts.net:8444\nRepo ' "both"
    assert_eq "web public, admin private" "$(dp_modes)" "short form"; assert_contains "$(dp_app_line shop)" "web public, admin private · " "in lists"
    _mkapp blog none "" 3000; dp_app_load blog; assert_eq none "$(dp_modes)" "one frontend: as before"
}
test_state_down_when_admin_missing() {
    docker_stopped_on_purpose() { return 1; }; al_ct_down() { [[ $1 != running ]]; }
    _running_two none "" "" none "" ""; dp_write_override /rel
    assert_eq up "$(dp_app_state ready "$(_cts web:running admin:running)")" "both run"
    assert_eq down "$(dp_app_state ready "$(_cts web:running)")" "admin has no container"
    assert_eq down "$(dp_app_state ready "$(_cts web:running admin:exited)")" "admin crashed"
    _release web=8080/; dp_write_override /rel
    assert_eq up "$(dp_app_state ready "$(_cts web:running)")" "not in the running version"
}
test_website_data_has_frontends() {
    _tailnet; _two public shop.example.com "" private "" 8444; _cf_ready_stub; _mkapp blog none "" 3000
    source /src/lib/modules/87-website/data.sh; wb_mask() { cat; }; docker_state() { echo ready; }
    local o; o=$(wb_t_apps)
    assert_eq '[{"service":"web","mode":"public","url":"https://shop.example.com"},{"service":"admin","mode":"private","url":"https://srv.ts.net:8444"}]' "$(jq -c '.apps[] | select(.name == "shop").sites' <<<"$o")" "both"
    assert_eq "null none" "$(jq -r '.apps[] | select(.name == "blog") | "\(.sites) \(.mode)"' <<<"$o")" "one frontend: as before"
}
test_backup_todo_sees_private_frontend() {
    source /src/lib/modules/48-backup/restore.sh; _two public shop.example.com "" private "" 8444
    assert_contains "$(sb_todo_text "")" "Tailscale > Log in" "needed for admin"
}
test_help_explains_frontends() {
    local h; h=$(dp_help_text)
    assert_contains "$h" "SEVERAL FRONTENDS IN ONE APP" "section"; assert_contains "$h" "/api/internal/" "internal routes"
    assert_contains "$h" "web-app-template-multi" "template"
}

# --- found by the review: settings changed meanwhile, code that was never deployed -----------------
test_edit_menu_keeps_a_mode_changed_meanwhile() {
    _running_two none "" "" public admin.example.com ""; dp_deploy() { :; }
    # while the branch question is open, another session makes admin private and links a database
    _dp_edit_branch() { sed -i 's/^APP_SITE=.*/APP_SITE=admin|8080|private||8444|18001|\//; s/^APP_DB=.*//' "$DP_APPS_DIR/shop/app.conf"; echo APP_DB=shop >>"$DP_APPS_DIR/shop/app.conf"; echo dev; }
    ANSWERS=$'branch\nno'; dp_edit_app shop >"$T/out"
    assert_eq "admin|8080|private||8444|18001|/" "$(_saved)" "still private"
    dp_app_load shop; assert_eq "dev shop" "$APP_BRANCH $APP_DB" "the branch is changed, nothing else"
}
test_edit_database_keeps_a_mode_changed_meanwhile() {
    _running_two none "" "" public admin.example.com ""
    _dp_link_db() { sed -i 's/^APP_SITE=.*/APP_SITE=admin|8080|private||8444|18001|\//' "$DP_APPS_DIR/shop/app.conf"; APP_DB=shop; }
    ANSWERS=$'db\nno'; dp_edit_app shop >"$T/out"
    assert_eq "admin|8080|private||8444|18001|/" "$(_saved)" "still private"; dp_app_load shop; assert_eq shop "$APP_DB" "database"
}
test_deploy_keeps_settings_changed_during_the_build() {
    _deploy_two none "" "" none "" ""; _prev_release; _release web=8080/
    dp_build() { sed -i 's/^APP_BRANCH=.*//' "$DP_APPS_DIR/shop/app.conf"; printf 'APP_BRANCH=dev\nAPP_DB=shop\n' >>"$DP_APPS_DIR/shop/app.conf"; }
    assert_true ok dp_deploy shop; dp_app_load shop
    assert_eq "dev shop 0" "$APP_BRANCH $APP_DB ${#APP_SITES[@]}" "kept, and admin is gone"
}
test_mode_change_keeps_settings_changed_meanwhile() {
    _running_two none "" "" private "" 8444
    dp_health_wait() { echo APP_DB=shop >>"$DP_APPS_DIR/shop/app.conf"; }
    assert_true ok dp_site_change_mode shop admin none "" ""; dp_app_load shop
    assert_eq "shop admin|8080|none|||18001|/" "$APP_DB ${APP_SITES[*]}" "both"
}
test_mode_change_builds_the_running_version() {      # a failed build may have left newer images behind
    _running_two none "" "" private "" 8444; dp_build() { echo "build $1" >>"$T/all.log"; [[ ${BUILD:-ok} == ok ]]; }
    assert_true ok dp_site_change_mode shop admin public admin.example.com ""
    assert_contains "$(grep '^build' "$T/all.log")" 1111111 "the version that runs"
    assert_true "before anything is closed" test "$(_line "build ")" -lt "$(_line "serve --https=8444 off")"
    BUILD=bad; : >"$T/all.log"
    assert_false "stops" dp_site_change_mode shop admin none "" ""
    assert_contains "$DP_REASON" "could not be built" "why"; assert_contains "$(_saved)" "public|admin.example.com" "mode kept"
    assert_eq "" "$(grep -E ' up -d|PUT|DELETE' "$T/all.log")" "nothing touched"
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
