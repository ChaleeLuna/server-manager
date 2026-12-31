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

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
