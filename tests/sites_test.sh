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
    assert_eq "app-shop app-shop.admin" "$(dp_site_alias web) $(dp_site_alias admin)" "names"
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
    assert_contains "$(_block admin "$y")" "aliases: [app-shop.admin]" "alias"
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
    assert_eq "shop.example.com>http://app-shop:8080 admin.example.com>http://app-shop.admin:8080" \
        "$(dp_cf_ingress_json | jq -r '.config.ingress[] | select(.hostname) | "\(.hostname)>\(.service)"' | xargs)" "routes"
}
test_disconnect_removes_every_record() {
    _cf_ready_stub; _two public shop.example.com "" public admin.example.com ""
    dp_cf_dns_del() { echo "$1" >>"$T/calls"; }; dp_cf_disconnect no
    assert_eq "shop.example.com admin.example.com" "$(xargs <"$T/calls")" "both"
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
