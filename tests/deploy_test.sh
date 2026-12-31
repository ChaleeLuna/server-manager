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
    ui_menu()  { printf 'MENU %s\n%s\n' "$1" "$2" >>"$T/ui.log"; local a; a=$(_answer); [[ -n $a ]] || return 1; printf '%s' "$a"; }
    run_visible() { shift; "$@"; }
    clear() { :; }
    _dp_docker_ok() { return 0; }          # Docker checks: tests source apps.sh again to use the real one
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
    assert_contains "$y" 'ports: !override ["127.0.0.1:18000:3000"]' "local port only"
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
    _docker_reply() { [[ $* == *"version --short"* ]] && echo 2.24.3; return 0; }
    assert_false patch dp_compose_version_ok
    _docker_reply() { [[ $* == *"version --short"* ]] && echo 2.26.1-4; return 0; }
    assert_true debian dp_compose_version_ok
}
test_compose_argv() {
    _app private; dp_compose /rel up -d
    assert_contains "$(cat "$T/docker.log")" "docker compose -p sm-shop --project-directory /rel -f /rel/docker-compose.prod.yml -f $DP_APPS_DIR/shop/compose.server.yml up -d" "argv"
}

# --- Task 3: Cloudflare -----------------------------------------------------------------
test_cf_token_not_in_argv() {
    CF_TOKEN=secret123456; _curl_reply() { echo '{"success":true,"result":[]}'; }
    dp_cf_api GET /zones >/dev/null
    assert_not_contains "$(cat "$T/curl.log")" secret123456 "token not in argv"
    assert_contains "$(cat "$T/curl.log")" "https://api.cloudflare.com/client/v4/zones" "url"
}
test_cf_api_error_message() {
    _curl_reply() { echo '{"success":false,"errors":[{"message":"Invalid API Token"}]}'; }
    assert_false fails dp_cf_api GET /zones; assert_eq "Invalid API Token" "$DP_CF_ERROR" "error"
}
test_cf_api_retries_once_on_network_error() {
    _curl_reply() { echo x >>"$T/tries"; return 6; }
    assert_false fails dp_cf_api GET /zones
    assert_eq 2 "$(wc -l <"$T/tries")" "two tries"; assert_eq "no answer from Cloudflare" "$DP_CF_ERROR" "error"
}
test_cf_zone_for_longest_match() {
    _curl_reply() { echo '{"success":true,"result":[{"id":"z1","name":"example.com"},{"id":"z2","name":"app.example.com"}]}'; }
    assert_eq z2 "$(dp_cf_zone_for a.app.example.com)" "longest"; assert_eq z1 "$(dp_cf_zone_for example.com)" "apex"
    assert_false none dp_cf_zone_for example.org
    assert_false notsuffix dp_cf_zone_for badexample.com
}
test_cf_connect_bad_token_keeps_old_conf() {
    printf 'CF_TOKEN=old\nCF_TUNNEL_ID=t1\n' >"$DP_CF_CONF"
    _curl_reply() { echo '{"success":false,"errors":[{"message":"Invalid API Token"}]}'; }
    assert_false fails dp_cf_connect newtoken
    assert_contains "$(cat "$DP_CF_CONF")" CF_TOKEN=old "old conf kept"
}
test_cf_connect_creates_tunnel_and_starts_cloudflared() {
    _curl_reply() { case "$*" in
        *tokens/verify*) echo '{"success":true,"result":{"status":"active"}}';;
        *"/zones?"*) echo '{"success":true,"result":[{"id":"z1","name":"example.com","account":{"id":"acc1"}}]}';;
        *"cfd_tunnel?name"*) echo '{"success":true,"result":[]}';;
        *"-X POST"*cfd_tunnel*) echo '{"success":true,"result":{"id":"tun1"}}';;
        *cfd_tunnel/tun1/token*) echo '{"success":true,"result":"RUNTOKEN123"}';;
        *) echo '{"success":true,"result":{}}';; esac; }
    assert_true ok dp_cf_connect newtoken
    dp_cf_load
    assert_eq acc1 "$CF_ACCOUNT" "account"; assert_eq tun1 "$CF_TUNNEL_ID" "tunnel"
    assert_eq "TUNNEL_TOKEN=RUNTOKEN123" "$(cat "$DP_CFD_DIR/tunnel.env")" "run token"
    assert_eq 600 "$(stat -c %a "$DP_CFD_DIR/tunnel.env")" "env mode"; assert_eq 600 "$(stat -c %a "$DP_CF_CONF")" "conf mode"
    assert_contains "$(cat "$DP_CFD_DIR/compose.yml")" "container_name: server-manager-cloudflared" "compose"
    assert_contains "$(cat "$T/docker.log")" "up -d" "started"
}
test_cf_connect_no_zones() {
    _curl_reply() { case "$*" in *tokens/verify*) echo '{"success":true,"result":{}}';; *) echo '{"success":true,"result":[]}';; esac; }
    assert_false fails dp_cf_connect tok; assert_contains "$DP_CF_ERROR" "sees no domain" "msg"
}
test_cf_ingress_lists_public_apps_only() {
    _mkapp a public a.example.com 3000; _mkapp b private "" 4000; _mkapp c public c.example.com 80; _mkapp d public "" 81
    local j; j=$(dp_cf_ingress_json)
    assert_eq '["a.example.com","c.example.com"]' "$(jq -c '[.config.ingress[].hostname|select(.)]' <<<"$j")" "hosts"
    assert_eq "http://app-a:3000" "$(jq -r '.config.ingress[0].service' <<<"$j")" "service"
    assert_eq "http_status:404" "$(jq -r '.config.ingress[-1].service' <<<"$j")" "catch-all"
}
_dns_reply() { # content of the existing record ('' = none) [comment]
    DNS_CONTENT=$1 DNS_COMMENT=${2-server-manager}
    _curl_reply() { case "$*" in *"/zones?"*) echo '{"success":true,"result":[{"id":"z1","name":"example.com"}]}';;
        *"dns_records?name"*) if [[ -n $DNS_CONTENT ]]; then echo "{\"success\":true,\"result\":[{\"id\":\"r1\",\"content\":\"$DNS_CONTENT\",\"comment\":\"$DNS_COMMENT\"}]}"; else echo '{"success":true,"result":[]}'; fi;;
        *) echo '{"success":true,"result":{}}';; esac; }
}
test_dns_refuses_foreign_record() {
    CF_TUNNEL_ID=t1; _dns_reply 1.2.3.4
    assert_false refused dp_cf_dns_add shop.example.com
    assert_not_contains "$(cat "$T/curl.log")" "-X POST" "no create"; assert_not_contains "$(cat "$T/curl.log")" "-X PUT" "no overwrite"
    assert_contains "$DP_CF_ERROR" "already exists and points elsewhere" "msg"
}
test_dns_add_creates_cname() {
    CF_TUNNEL_ID=t1; _dns_reply ""
    assert_true ok dp_cf_dns_add shop.example.com
    assert_contains "$(cat "$T/curl.log")" "-X POST" "created"
}
test_dns_add_ours_is_ok() {
    CF_TUNNEL_ID=t1; _dns_reply t1.cfargotunnel.com
    assert_true ok dp_cf_dns_add shop.example.com; assert_not_contains "$(cat "$T/curl.log")" "-X POST" "nothing new"
}
test_dns_del_only_ours() {
    CF_TUNNEL_ID=t1; _dns_reply other.cfargotunnel.com
    dp_cf_dns_del shop.example.com
    assert_not_contains "$(cat "$T/curl.log")" "-X DELETE" "foreign record kept"
    : >"$T/curl.log"; _dns_reply t1.cfargotunnel.com
    dp_cf_dns_del shop.example.com
    assert_contains "$(cat "$T/curl.log")" "-X DELETE" "ours deleted"
}
test_quick_link_reads_url() {
    _mkapp shop public "" 3000; dp_app_load shop
    _docker_reply() { [[ $1 == logs ]] && echo "INF |  https://blue-cat-12.trycloudflare.com  |"; return 0; }
    assert_eq https://blue-cat-12.trycloudflare.com "$(dp_quick_start shop)" "url"
    assert_contains "$(cat "$T/docker.log")" "--network server-manager-web cloudflare/cloudflared:latest tunnel --no-autoupdate --url http://app-shop:3000" "run"
}

# --- Task 4: Tailscale ------------------------------------------------------------------
test_ts_dnsname_strips_dot() {
    _tailscale_reply() { [[ $1 == status ]] && echo '{"Self":{"DNSName":"srv.tail1234.ts.net."}}'; return 0; }
    assert_eq srv.tail1234.ts.net "$(dp_ts_dnsname)" "name"; assert_eq https://srv.tail1234.ts.net:8443 "$(dp_ts_url 8443)" "url"
}
test_ts_dnsname_not_logged_in() {
    _tailscale_reply() { [[ $1 == status ]] && echo '{"Self":{"DNSName":""}}'; return 0; }
    assert_false none dp_ts_dnsname
}
test_ts_serve_args() {
    dp_ts_serve_on 8443 18000
    assert_contains "$(cat "$T/tailscale.log")" "serve --bg --https=8443 http://127.0.0.1:18000" "args"
}
test_ts_serve_https_hint() {
    _tailscale_reply() { echo "error: HTTPS is not enabled for your tailnet"; return 1; }
    assert_false fails dp_ts_serve_on 8443 18000
    assert_contains "$DP_REASON" "HTTPS is not enabled" "first line"
    assert_contains "$DP_REASON" "turn on HTTPS Certificates" "hint"
}

# --- Task 5: online / offline / URL -----------------------------------------------------
test_online_public_adds_dns_and_routes() {
    _cf_ready_stub; _mkapp shop public shop.example.com 3000; dp_app_load shop
    dp_cf_dns_add() { echo "dns_add $1" >>"$T/calls"; }; dp_cf_apply_ingress() { echo ingress >>"$T/calls"; }
    dp_online; assert_eq $'dns_add shop.example.com\ningress' "$(cat "$T/calls")" "order"
    assert_eq https://shop.example.com "$(dp_url)" "url"
}
test_online_public_dns_error() {
    _cf_ready_stub; _mkapp shop public shop.example.com 3000; dp_app_load shop
    dp_cf_dns_add() { DP_CF_ERROR="a DNS record for shop.example.com already exists and points elsewhere - not changed"; return 1; }
    assert_false fails dp_online; assert_contains "$DP_REASON" "already exists" "reason"
}
test_online_public_without_cf_is_ok() {
    _mkapp shop public shop.example.com 3000; dp_app_load shop
    assert_true ok dp_online; assert_eq "no domain yet - use Quick test link" "$(dp_url)" "url"
}
test_online_private_serves() {
    _mkapp shop private "" 3000; printf 'APP_TS_PORT=8443\nAPP_LOCAL_PORT=18000\n' >>"$DP_APPS_DIR/shop/app.conf"; dp_app_load shop
    dp_online; assert_contains "$(cat "$T/tailscale.log")" "serve --bg --https=8443 http://127.0.0.1:18000" "serve"
}
test_url_none_mode() {
    _mkapp shop none "" 3000; echo APP_LOCAL_PORT=18000 >>"$DP_APPS_DIR/shop/app.conf"; dp_app_load shop
    assert_eq "http://127.0.0.1:18000 (this server only)" "$(dp_url)" "url"
}
test_offline_private_turns_serve_off() {
    dp_offline private "" 8443; assert_contains "$(cat "$T/tailscale.log")" "serve --https=8443 off" "off"
}
test_offline_public_removes_dns_then_routes() {
    _cf_ready_stub
    dp_cf_dns_del() { echo "dns_del $1" >>"$T/calls"; }; dp_cf_apply_ingress() { echo ingress >>"$T/calls"; }
    dp_offline public shop.example.com ""; assert_eq $'dns_del shop.example.com\ningress' "$(cat "$T/calls")" "both"
}

# --- Task 6: releases, build, start, health ---------------------------------------------
test_workspace_path() { _app private; assert_eq "$DP_RUNNER_DIR/shop/_work/shop/shop" "$(dp_workspace)" "path"; }
test_on_branch() {
    _app private; APP_BRANCH=main
    _git_reply() { [[ $* == *"branch -r --contains HEAD"* ]] && printf '  origin/feature\n  origin/main\n'; return 0; }
    assert_true on dp_on_branch /ws
    _git_reply() { [[ $* == *"branch -r --contains HEAD"* ]] && printf '  origin/feature\n  origin/main-old\n'; return 0; }
    assert_false off dp_on_branch /ws
}
test_trim_keeps_current_and_previous() {
    _app private; local d=$DP_SRV/shop/releases i; for i in 1 2 3 4 5 6 7 8; do mkdir -p "$d/2026010$i-000000-aaaaaa$i"; done
    dp_set_current "$d/20260101-000000-aaaaaa1"; dp_trim_releases 20260102-000000-aaaaaa2
    assert_eq 7 "$(ls "$d" | wc -l)" "5 newest + current + previous"
    assert_true cur test -d "$d/20260101-000000-aaaaaa1"; assert_false old test -d "$d/20260103-000000-aaaaaa3"
    assert_eq 20260101-000000-aaaaaa1 "$(dp_current)" "current"
    assert_eq aaaaaa8 "$(dp_rel_sha "$(dp_releases | head -n1)")" "newest first + sha"
}
test_build_timeout() {
    _app private; DP_BUILD_TIMEOUT=1
    _docker_reply() { [[ $* == *" build"* ]] && sleep 5; return 0; }
    local t0=$SECONDS rc; dp_build /rel; rc=$?
    assert_eq 124 "$rc" "timed out"; assert_true quick test $(( SECONDS - t0 )) -le 3
}
test_build_passes_exit_code() {
    _app private; _docker_reply() { [[ $* == *" build"* ]] && return 3; return 0; }
    dp_build /rel; assert_eq 3 "$?" "exit code"
}
test_health_ok_with_oneshot_exit0() {
    _app private
    _docker_reply() { [[ $1 == ps ]] && printf 'web|running|Up 3 seconds (healthy)\nmigrate|exited|Exited (0) 2 seconds ago\n'; return 0; }
    _curl_reply() { printf 404; }
    assert_true ok dp_health_wait /rel
    assert_contains "$(cat "$T/docker.log")" "label=com.docker.compose.project=sm-shop" "project filter"
}
test_health_fails_on_exit_code() {
    _app private
    _docker_reply() { [[ $1 == ps ]] && printf 'web|exited|Exited (1) 1 second ago\n'; return 0; }
    assert_false fails dp_health_wait /rel; assert_eq "service web exited (code 1)" "$DP_REASON" "reason"; assert_eq web "$DP_BAD_SERVICE" "svc"
}
test_health_fails_unhealthy() {
    _app private
    _docker_reply() { [[ $1 == ps ]] && printf 'web|running|Up 9 seconds (unhealthy)\n'; return 0; }
    assert_false fails dp_health_wait /rel; assert_eq "service web is unhealthy" "$DP_REASON" "reason"
}
test_health_not_ready_in_time() {
    _app private
    _docker_reply() { [[ $1 == ps ]] && printf 'web|running|Up 1 second (health: starting)\n'; return 0; }
    assert_false fails dp_health_wait /rel; assert_eq "not ready after 2 s" "$DP_REASON" "reason"
}
test_health_fails_on_500() {
    _app private
    _docker_reply() { [[ $1 == ps ]] && printf 'web|running|Up 3 seconds\n'; return 0; }
    _curl_reply() { printf 502; }
    assert_false fails dp_health_wait /rel; assert_contains "$DP_REASON" "no answer on port 18000/" "reason"
}

# --- Task 7: deploy, rollback, lock, Telegram -------------------------------------------
# _deployable <app>  - private app on port 3000/18000 with a checkout at sha abcdef1234567
_deployable() {
    _mkapp "$1" private "" 3000; printf 'APP_LOCAL_PORT=18000\nAPP_TS_PORT=8443\n' >>"$DP_APPS_DIR/$1/app.conf"
    mkdir -p "$DP_RUNNER_DIR/$1/_work/$1/$1"; echo code >"$DP_RUNNER_DIR/$1/_work/$1/$1/app.js"
    DEPLOY_WS=$DP_RUNNER_DIR/$1/_work/$1/$1
    _git_reply() { case "$*" in *"rev-parse HEAD"*) echo abcdef1234567;; *"archive --format=tar"*) command tar -C "$DEPLOY_WS" -cf - .;; *"branch -r --contains"*) echo '  origin/main';; esac; return 0; }
    _docker_reply() { case "$*" in *"version --short"*) echo 2.29.1;; *"config --services"*) echo web;;
        *"config --format json"*) echo '{"services":{"web":{}}}';; esac; return 0; }
    getent() { return 1; }                 # tests of other files may have made the runner user
    HEALTH=ok
    dp_health_wait() { [[ $HEALTH == ok ]] || { DP_REASON="service web exited (code 1)"; DP_BAD_SERVICE=web; return 1; }; }
    dp_ts_serve_on() { :; }
}
_prev_release() { mkdir -p "$DP_SRV/shop/releases/20260101-000000-1111111"; APP_NAME=shop dp_set_current "$DP_SRV/shop/releases/20260101-000000-1111111"; }
test_deploy_ok_first_time() {
    _deployable shop
    assert_true ok dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "Deploy OK: shop abcdef1 (main) - https://" "telegram"
    assert_true cur test -L "$DP_SRV/shop/current"
    assert_contains "$(cat "$DP_HISTORY")" $'shop\tabcdef1\tOK' "history"
    assert_contains "$(cat "$STATE_DIR/deploy-shop.log")" "==> " "progress saved"
    assert_contains "$(cat "$DP_APPS_DIR/shop/compose.server.yml")" '127.0.0.1:18000:3000' "override"
}
test_deploy_fail_rolls_back() {
    _deployable shop; _prev_release
    dp_health_wait() { if [[ $1 == *1111111 ]]; then return 0; fi; DP_REASON="service web exited (code 1)"; DP_BAD_SERVICE=web; return 1; }
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "Deploy FAILED: shop abcdef1 - service web exited (code 1) - rolled back to 1111111" "telegram"
    assert_contains "$(readlink "$DP_SRV/shop/current")" 1111111 "current unchanged"
    assert_contains "$(cat "$DP_HISTORY")" $'abcdef1\tROLLED-BACK' "history"
}
test_deploy_rollback_also_fails() {
    _deployable shop; _prev_release; HEALTH=fail
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "rollback to 1111111 also FAILED" "telegram"
}
test_deploy_first_fail_downs() {
    _deployable shop; HEALTH=fail
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "Deploy FAILED: shop abcdef1 - service web exited (code 1) (first deploy, nothing to roll back to)" "telegram"
    assert_contains "$(cat "$T/docker.log")" " down" "compose down"
}
test_deploy_build_fail_keeps_old() {
    _deployable shop; _prev_release
    dp_build() { return 1; }
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "Deploy FAILED: shop abcdef1 - build failed - still running 1111111" "telegram"
    assert_not_contains "$(cat "$T/docker.log")" " up -d" "nothing started"
    assert_contains "$(readlink "$DP_SRV/shop/current")" 1111111 "current unchanged"
}
test_deploy_refuses_other_branch() {
    _deployable shop; _git_reply() { case "$*" in *rev-parse*) echo abcdef1234567;; *branch*) echo '  origin/feature';; esac; }
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "this commit is not on main - not deployed" "reason"
    assert_not_contains "$(cat "$T/docker.log")" " build" "no build"
}
test_deploy_no_checkout() {
    _deployable shop; rm -rf "$DP_RUNNER_DIR/shop/_work"
    assert_false fails dp_deploy shop; assert_contains "$(cat "$T/tg.log")" "no checkout yet - push to main or run the workflow" "reason"
}
test_deploy_compose_check_refusal() {
    _deployable shop
    _docker_reply() { case "$*" in *"version --short"*) echo 2.29.1;; *"config --services"*) echo web;;
        *"config --format json"*) echo '{"services":{"web":{"network_mode":"host"}}}';; esac; return 0; }
    assert_false fails dp_deploy shop; assert_contains "$(cat "$T/tg.log")" "network_mode: host" "reason"
}
test_deploy_rejects_bad_name() {
    local n; for n in ../x "a b" Shop "" nosuchapp; do assert_false "name $n" dp_deploy "$n"; done
    assert_eq 0 "$(wc -l <"$T/docker.log")" "no docker call"
}
test_deploy_masks_secrets() {
    _deployable shop; echo 'API_KEY=supersecret99' >"$DP_APPS_DIR/shop/.env"; HEALTH=fail
    dp_service_logs() { echo "boom key=supersecret99"; }
    local out; out=$(dp_deploy shop 2>&1)
    assert_not_contains "$out$(cat "$T/tg.log" "$STATE_DIR/deploy-shop.log")" supersecret99 "masked everywhere"
    assert_contains "$(cat "$T/tg.log")" "key=***" "masked line kept"
}
test_deploy_build_error_goes_to_telegram() {
    _deployable shop; _prev_release
    dp_build() { printf '%s\n' '#1 noise' '------' ' > [build 4/4] RUN npm run build:' "0.5 src/a.ts(3,1): error TS2304: Cannot find name 'x' <T>" '------' 'failed to solve: exit code: 2'; return 1; }
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "error TS2304: Cannot find name 'x'" "the reason"
    assert_contains "$(cat "$T/tg.log")" "failed to solve: exit code: 2" "the end"
    assert_not_contains "$(cat "$T/tg.log")" "#1 noise" "only the error"
    assert_contains "$(cat "$T/tg.log")" "Logs > Failed deploys" "where the rest is"
}
test_deploy_service_error_goes_to_telegram() {
    _deployable shop; HEALTH=fail
    dp_service_logs() { local i; for i in {1..50}; do echo "line $i"; done; printf '%s\n' boom boom boom; }
    dp_deploy shop >"$T/out"
    assert_contains "$(cat "$T/tg.log")" "line 50" "newest lines"; assert_not_contains "$(cat "$T/tg.log")" "line 30" "not all"
    assert_eq 1 "$(grep -c boom "$T/tg.log")" "a repeated line once"
    assert_contains "$(cat "$STATE_DIR"/deploy-errors/shop/*.log)" "line 1" "all of them in the kept log"
}
test_deploy_up_error_goes_to_telegram() {
    _deployable shop; dp_up() { echo "Bind for 127.0.0.1:18000 failed: port is already allocated"; return 1; }
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "port is already allocated" "docker's reason"
}
test_deploy_keeps_failed_logs() {
    _deployable shop; HEALTH=fail; mkdir -p "$DP_ERRORS/shop"
    local i; for i in {10..21}; do echo old >"$DP_ERRORS/shop/202601$i-000000.log"; done
    dp_deploy shop >"$T/out"
    assert_eq 10 "$(dp_error_logs shop | wc -l)" "ten kept"
    assert_contains "$(cat "$DP_ERRORS/shop/$(dp_error_logs shop | head -n1)")" "FAILED: service web exited" "the new one"
    assert_eq 600 "$(stat -c %a "$DP_ERRORS/shop/$(dp_error_logs shop | head -n1)")" "private"
    HEALTH=ok; dp_deploy shop >"$T/out"; assert_eq 10 "$(dp_error_logs shop | wc -l)" "a good deploy adds none"
}
test_deploy_error_masks_before_cutting() {
    _deployable shop; echo 'API_KEY=supersecret99' >"$DP_APPS_DIR/shop/.env"; HEALTH=fail
    dp_service_logs() { printf '%0195d supersecret99\n' 0; }
    dp_deploy shop >"$T/out"
    assert_not_contains "$(cat "$T/out" "$T/tg.log" "$DP_ERRORS"/shop/*)" "super" "no part of it"
}
test_deploy_excerpt_fits_telegram() {
    _app private; local i out
    out=$(for i in {1..30}; do printf "$i%0300d\n" 0 | tr 0 '<'; done | _dp_excerpt 30 | tg_html)
    assert_true "not empty" test -n "$out"; assert_true "short enough" test "${#out}" -le 3300
    out=$(printf 'x%.0s' {1..199}; echo 'ผิดพลาด'); out=$(_dp_excerpt <<<"$out")
    assert_eq "$out" "$(iconv -f UTF-8 -t UTF-8 <<<"$out" 2>/dev/null)" "no half letters"
}
test_deploy_says_when_telegram_is_off() {
    _deployable shop; HEALTH=fail; tg_load() { return 1; }
    dp_deploy shop >"$T/out"; assert_contains "$(cat "$T/out")" "Telegram is not set up" "said"
}
test_health_names_the_slow_service() {
    _app private; _docker_reply() { [[ $1 == ps ]] && printf 'api|running|Up 1 second (health: starting)\nweb|running|Up 1 second\n'; return 0; }
    assert_false fails dp_health_wait /rel; assert_eq api "$DP_BAD_SERVICE" "its log is the one to read"
}
test_rollback_failure_keeps_its_log() {
    _deployable shop; HEALTH=fail; mkdir -p "$DP_SRV/shop/releases/20260101-000000-1111111"
    dp_service_logs() { echo "old one is broken too"; }
    dp_rollback shop 20260101-000000-1111111 >"$T/out"; assert_eq 1 $? "fails"
    assert_contains "$(cat "$T/tg.log")" "old one is broken too" "telegram"
    assert_contains "$(cat "$DP_ERRORS"/shop/*.log)" "old one is broken too" "kept"
}
test_failed_deploys_menu() {
    _mkapp shop none "" 3000; ANSWERS=$'20260102-030405.log\n<cancel>'; mkdir -p "$DP_ERRORS/shop"
    dp_failed_menu shop; assert_contains "$(cat "$T/ui.log")" "No failed deploy" "none yet"
    printf 'FAILED: build failed\nwhole output\n' >"$DP_ERRORS/shop/20260102-030405.log"
    dp_failed_menu shop; assert_contains "$(cat "$T/ui.log")" "whole output" "shown"
}
test_deploy_online_failure_is_reported() {
    _deployable shop; dp_online() { DP_REASON="tailscale serve failed: x"; return 1; }
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "but going online FAILED: tailscale serve failed: x" "telegram"
}
test_deploy_lock_waits() {
    _deployable shop
    ( flock 9; sleep 2 ) 9>"$STATE_DIR/deploy-shop.lock" &
    sleep 0.3; local t0=$SECONDS; dp_deploy shop >/dev/null; assert_true waited test $(( SECONDS - t0 )) -ge 1
    wait
}
test_rollback_menu_action() {
    _deployable shop; mkdir -p "$DP_SRV/shop/releases/20260101-000000-1111111" "$DP_SRV/shop/releases/20260102-000000-2222222"
    APP_NAME=shop dp_set_current "$DP_SRV/shop/releases/20260102-000000-2222222"
    assert_true ok dp_rollback shop 20260101-000000-1111111
    assert_contains "$(readlink "$DP_SRV/shop/current")" 1111111 "moved"
    assert_contains "$(cat "$T/tg.log")" "Rollback OK: shop to 1111111" "telegram"
    assert_false badrel dp_rollback shop ../../etc
}
test_cli_flag_wired() { assert_contains "$(cat /src/server-manager.sh)" 'dp_deploy_cli "${2:-}"' "flag"; }

# --- Task 8: runner, sudo rule, workflow ------------------------------------------------
test_sudoers_text_is_narrow() {
    SM_BASE_DIR=/opt/server-manager
    assert_eq "gh-runner ALL=(root) NOPASSWD: /opt/server-manager/server-manager.sh --deploy *" "$(dp_sudoers_text)" "rule"
}
test_sudoers_fallback_base_dir() {
    unset SM_BASE_DIR
    assert_contains "$(dp_sudoers_text)" "NOPASSWD: /src/server-manager.sh --deploy *" "from module path"
}
test_sudoers_not_installed_when_visudo_fails() {
    _visudo_reply() { return 1; }
    assert_false fails dp_sudoers_install; assert_false absent test -e "$DP_SUDOERS"
}
test_sudoers_installed_440() {
    SM_BASE_DIR=/opt/server-manager
    assert_true ok dp_sudoers_install
    assert_eq 440 "$(stat -c %a "$DP_SUDOERS")" "mode"; assert_contains "$(cat "$DP_SUDOERS")" "--deploy *" "rule"
    assert_contains "$(cat "$T/visudo.log")" "visudo -cf" "checked"
}
test_runner_user_created_once() {
    getent() { [[ $2 == gh-runner ]] && return 2; command getent "$@"; }
    dp_runner_user_ensure; assert_contains "$(cat "$T/useradd.log")" "--system" "created"
    : >"$T/useradd.log"; getent() { return 0; }
    dp_runner_user_ensure; assert_eq "" "$(cat "$T/useradd.log")" "not again"
}
test_runner_arch() {
    uname() { echo aarch64; }; assert_eq arm64 "$(dp_runner_arch)" "arm"
    uname() { echo x86_64; }; assert_eq x64 "$(dp_runner_arch)" "x64"
    uname() { echo armv7l; }; assert_false other dp_runner_arch
}
test_runner_latest_version() {
    _curl_reply() { echo '{"tag_name":"v2.321.0"}'; }
    assert_eq 2.321.0 "$(dp_runner_latest)" "version"
}
test_workflow_text() {
    SM_BASE_DIR=/opt/server-manager; _mkapp shop private "" 3000; dp_app_load shop
    local w; w=$(dp_workflow_text shop)
    assert_contains "$w" "runs-on: [self-hosted, sm-shop]" "label"; assert_contains "$w" "branches: [main]" "branch"
    assert_contains "$w" "uses: actions/checkout@v4" "checkout"; assert_contains "$w" "run: sudo /opt/server-manager/server-manager.sh --deploy shop" "run"
    assert_contains "$w" "concurrency: deploy-shop" "concurrency"; assert_contains "$w" "workflow_dispatch:" "manual run"
}
test_runner_state() {
    assert_eq "not installed" "$(dp_runner_state shop)" "none"
    mkdir -p "$DP_RUNNER_DIR/shop"; echo "actions.runner.me-shop.srv-shop.service" >"$DP_RUNNER_DIR/shop/.service"
    _systemctl_reply() { echo active; return 0; }; assert_eq running "$(dp_runner_state shop)" "running"
    _systemctl_reply() { echo inactive; return 3; }; assert_eq stopped "$(dp_runner_state shop)" "stopped"
}
test_cli_exports_base_dir() { assert_contains "$(cat /src/server-manager.sh)" 'export SM_BASE_DIR="$BASE_DIR"' "export"; }

# --- Task 9: add / edit / remove apps ---------------------------------------------------
test_add_app_private_writes_conf() {
    dp_ts_installed() { return 0; }; dp_runner_install() { echo "runner $*" >>"$T/calls"; }
    ANSWERS=$'\nme/shop\nshop\nmain\ndocker-compose.prod.yml\nweb\n3000\nprivate\nno\nREGTOKEN'
    dp_add_app; dp_app_load shop
    assert_eq private "$APP_MODE" "mode"; assert_eq 18000 "$APP_LOCAL_PORT" "local"; assert_eq 8443 "$APP_TS_PORT" "ts"
    assert_eq main "$APP_BRANCH" "default branch"; assert_eq docker-compose.prod.yml "$APP_COMPOSE" "default compose"
    assert_contains "$(cat "$T/calls")" "runner shop REGTOKEN" "runner"
    assert_contains "$(cat "$T/ui.log")" "--deploy shop" "workflow shown"; assert_contains "$(cat "$T/tg.log")" "App added: shop" "tg"
}
test_add_app_refuses_bad_then_takes_good_name() {
    dp_runner_install() { :; }
    ANSWERS=$'\nme/shop\nBad Name\nshop\nmain\ndocker-compose.prod.yml\nweb\n3000\nnone\nno\n'
    dp_add_app; assert_true saved test -f "$DP_APPS_DIR/shop/app.conf"
    assert_contains "$(cat "$T/ui.log")" "small letters" "told why"
    assert_contains "$(cat "$T/ui.log")" "install the runner later" "runner skipped"
}
test_add_app_refuses_existing_name() {
    _mkapp shop none "" 1
    ANSWERS=$'\nme/shop\nshop\n<cancel>'
    dp_add_app; assert_contains "$(cat "$T/ui.log")" "already exists" "msg"
}
test_add_app_cancel_saves_nothing() {
    ANSWERS=$'\nme/shop\nshop\n<cancel>'
    dp_add_app; assert_false nothing test -e "$DP_APPS_DIR/shop"
}
test_add_app_private_needs_tailscale() {
    dp_ts_installed() { return 1; }
    ANSWERS=$'\nme/shop\nshop\nmain\ndocker-compose.prod.yml\nweb\n3000\nprivate'
    dp_add_app; assert_false notsaved test -e "$DP_APPS_DIR/shop/app.conf"; assert_contains "$(cat "$T/ui.log")" "Tailscale is not installed" "msg"
}
test_add_app_with_db_writes_url() {
    dp_runner_install() { :; }; db_need_running() { return 0; }; db_create_user() { echo "$*" >"$T/dbargs"; printf 'PW12345678'; }
    ANSWERS=$'\nme/shop\nshop-web\n\n\nweb\n3000\nnone\nyes\n'
    dp_add_app
    assert_eq "shop_web shop_web" "$(cat "$T/dbargs")" "db user + db"
    assert_contains "$(cat "$DP_APPS_DIR/shop-web/.env")" "DATABASE_URL=postgresql://shop_web:PW12345678@server-manager-postgres:5432/shop_web" "url"
    assert_eq 600 "$(stat -c %a "$DP_APPS_DIR/shop-web/.env")" "mode"
    dp_app_load shop-web; assert_eq shop_web "$APP_DB" "linked"
}
test_add_app_public_refuses_used_host() {
    _cf_ready_stub; dp_cf_zone_for() { echo z1; }; dp_runner_install() { :; }; _mkapp other public shop.example.com 80
    ANSWERS=$'\nme/shop\nshop\nmain\ndocker-compose.prod.yml\nweb\n3000\npublic\nshop.example.com\n'
    dp_add_app; assert_false notsaved test -f "$DP_APPS_DIR/shop/app.conf"; assert_contains "$(cat "$T/ui.log")" "already used by other" "msg"
}
test_add_app_public_host_outside_zones() {
    _cf_ready_stub; dp_cf_zone_for() { return 1; }
    ANSWERS=$'\nme/shop\nshop\nmain\ndocker-compose.prod.yml\nweb\n3000\npublic\nshop.other.org\n'
    dp_add_app; assert_false notsaved test -f "$DP_APPS_DIR/shop/app.conf"; assert_contains "$(cat "$T/ui.log")" "not in a domain" "msg"
}
test_add_app_public_without_cf_notes_quick_link() {
    dp_runner_install() { :; }
    ANSWERS=$'\nme/shop\nshop\nmain\ndocker-compose.prod.yml\nweb\n3000\npublic\nno\n'
    dp_add_app; dp_app_load shop
    assert_eq public "$APP_MODE" "mode"; assert_eq "" "$APP_HOST" "no host yet"
    assert_contains "$(cat "$T/ui.log")" "Quick test link" "note"
}
test_edit_mode_moves_online() {
    _mkapp shop private "" 3000; printf 'APP_TS_PORT=8443\nAPP_LOCAL_PORT=18000\n' >>"$DP_APPS_DIR/shop/app.conf"; _cf_ready_stub; dp_cf_zone_for() { echo z1; }
    dp_offline() { echo "offline $*" >>"$T/calls"; }; dp_online() { echo "online $APP_MODE" >>"$T/calls"; }; dp_deploy() { :; }
    ANSWERS=$'mode\npublic\nshop.example.com\nno'
    dp_edit_app shop
    assert_eq $'offline private  8443\nonline public' "$(cat "$T/calls")" "offline old, online new"
    dp_app_load shop; assert_eq shop.example.com "$APP_HOST" "saved"
}
test_edit_branch_asks_deploy() {
    _mkapp shop none "" 3000; dp_deploy() { echo "deploy $1" >>"$T/calls"; }
    ANSWERS=$'branch\n\nrelease\nyes'
    dp_edit_app shop
    dp_app_load shop; assert_eq release "$APP_BRANCH" "saved"; assert_eq "deploy shop" "$(cat "$T/calls")" "deployed"
}
test_edit_env_keeps_600() {
    _mkapp shop none "" 3000; EDITOR_CMD=true
    dp_edit_env shop; assert_eq 600 "$(stat -c %a "$DP_APPS_DIR/shop/.env")" "mode"
}
test_remove_app_survives_cf_error() {
    _mkapp shop public shop.example.com 3000; _cf_ready_stub; dp_runner_remove() { :; }; dp_quick_stop() { :; }
    dp_offline() { DP_REASON="Invalid API Token"; return 1; }
    mkdir -p "$DP_SRV/shop/releases/x"
    ANSWERS=$'yes\nno'
    dp_remove_app shop
    assert_false gone test -e "$DP_APPS_DIR/shop"; assert_false gone2 test -e "$DP_SRV/shop"
    assert_contains "$(cat "$T/ui.log")" "left in Cloudflare" "warned"
    assert_contains "$(cat "$T/tg.log")" "App removed: shop" "tg"
}
test_remove_app_keeps_volumes_and_db_by_default() {
    _mkapp shop none "" 3000; echo APP_DB=shop >>"$DP_APPS_DIR/shop/app.conf"; dp_runner_remove() { :; }; dp_quick_stop() { :; }
    db_drop_db() { echo "dropdb $1" >>"$T/calls"; }; db_drop_user() { echo "dropuser $1" >>"$T/calls"; }
    mkdir -p "$DP_SRV/shop/releases/r1"; APP_NAME=shop dp_set_current "$DP_SRV/shop/releases/r1"
    ANSWERS=$'yes\nno\nno'
    dp_remove_app shop
    assert_contains "$(cat "$T/docker.log")" " down" "down"; assert_not_contains "$(cat "$T/docker.log")" "down -v" "volumes kept"
    assert_false nodrop test -e "$T/calls"
}

# --- Task 10: menus, logs, help ---------------------------------------------------------
test_menu_header_counts() {
    _mkapp a none "" 1; _mkapp b none "" 2; dp_ts_dnsname() { echo srv.ts.net; }
    assert_contains "$(dp_menu_header)" "2 app(s) · Cloudflare: not set up · Tailscale: srv.ts.net" "header"
    _cf_ready_stub; CF_TUNNEL_NAME=server-manager-srv
    assert_contains "$(dp_menu_header)" "Cloudflare: connected (server-manager-srv)" "connected"
}
test_help_mentions_trust_and_volumes() {
    local h; h=$(dp_help_text)
    assert_contains "$h" "2FA" "trust"; assert_contains "$h" "named volume" "volumes"; assert_contains "$h" "HTTPS Certificates" "tailscale"
    assert_contains "$h" "Cloudflare Tunnel · Edit" "token permissions"; assert_contains "$h" ".github/workflows/deploy.yml" "workflow"
}
test_pick_app_item_text() {
    _mkapp shop private "" 3000; printf '2026-12-24 10:00:00\tshop\tabcdef1\tOK\thttps://x\n' >"$DP_HISTORY"
    ANSWERS=shop; dp_pick_app "Pick" >/dev/null
    assert_contains "$(cat "$T/ui.log")" "MENU Pick" "menu shown"
    assert_eq "private · not installed · last: OK 2026-12-24 10:00" "$(dp_app_line shop)" "item text"
}
test_history_text_newest_first() {
    printf '2026-12-01 10:00:00\ta\t1111111\tOK\tu1\n2026-12-02 10:00:00\tb\t2222222\tFAILED\tboom\n' >"$DP_HISTORY"
    local t; t=$(dp_history_text); assert_eq b "$(awk 'NR==1{print $3}' <<<"$t")" "newest first"
}

# --- Final review fixes -----------------------------------------------------------------
test_health_fails_on_restarting() {
    _app private
    _docker_reply() { [[ $1 == ps ]] && printf 'web|restarting|Restarting (1) 2 seconds ago\n'; return 0; }
    assert_false fails dp_health_wait /rel; assert_eq "service web keeps restarting" "$DP_REASON" "reason"; assert_eq web "$DP_BAD_SERVICE" "svc"
}
test_health_fails_when_restarted_since_start() {
    _app private
    _docker_reply() { case "$1" in ps) [[ $* == *" -aq"* ]] && echo c1 || printf 'web|running|Up 1 second\n';; inspect) echo "web 2";; esac; return 0; }
    _curl_reply() { printf 200; }
    assert_false fails dp_health_wait /rel; assert_eq "service web keeps restarting" "$DP_REASON" "reason"
}
test_mask_handles_inline_comment_and_spaces() {
    mkdir -p "$DP_APPS_DIR/shop"; printf 'API_KEY=abcdef123 # prod\nOTHER = zyxwvu987  \nQ="quoted # kept"\n' >"$DP_APPS_DIR/shop/.env"
    assert_eq "k=*** o=*** q=***" "$(echo 'k=abcdef123 o=zyxwvu987 q=quoted # kept' | dp_mask shop)" "masked"
}
test_release_refuses_symlinked_workspace() {
    _app private; mkdir -p "$T/elsewhere" "$DP_RUNNER_DIR/shop/_work/shop"; echo secret >"$T/elsewhere/x"
    ln -s "$T/elsewhere" "$DP_RUNNER_DIR/shop/_work/shop/shop"
    assert_false refused dp_release_new "$(dp_workspace)" abcdef1234
}


# --- minor fixes ------------------------------------------------------------------------
# _gitws <file=content...>  - real git repo at the app's checkout, one commit; git stub runs real git
_gitws() {
    local ws kv; ws=$(dp_workspace); mkdir -p "$ws"
    _git_reply() { command git "$@"; }
    command git -C "$ws" init -q -b main
    for kv in "$@"; do mkdir -p "$(dirname "$ws/${kv%%=*}")"; printf '%s\n' "${kv#*=}" >"$ws/${kv%%=*}"; done
    command git -C "$ws" add -A && command git -C "$ws" -c user.email=t@t -c user.name=t commit -qm one
    GITSHA=$(command git -C "$ws" rev-parse HEAD)
}
test_release_copies_commit_without_git_and_env_600() {
    _app private; _gitws src/a=hi; mkdir -p "$DP_APPS_DIR/shop"; echo K=v >"$DP_APPS_DIR/shop/.env"
    local rel; rel=$(dp_release_new "$(dp_workspace)" "$GITSHA")
    assert_eq hi "$(cat "$rel/src/a")" "copied"; assert_false nogit test -e "$rel/.git"
    assert_eq 600 "$(stat -c %a "$rel/.env")" "env mode"; assert_eq K=v "$(cat "$rel/.env")" "env copied"
    assert_contains "$rel" "-${GITSHA:0:7}" "sha7 in name"
}
test_release_uses_commit_not_worktree() {
    _app private; _gitws a=one; echo two >"$(dp_workspace)/a"; echo new >"$(dp_workspace)/untracked"
    local rel; rel=$(dp_release_new "$(dp_workspace)" "$GITSHA")
    assert_eq one "$(cat "$rel/a")" "committed content"; assert_false untracked test -e "$rel/untracked"
}
test_release_without_env_gets_empty_one() {
    _app private; _gitws f=x
    local rel; rel=$(dp_release_new "$(dp_workspace)" "$GITSHA")
    assert_true empty test -f "$rel/.env"; assert_eq 600 "$(stat -c %a "$rel/.env")" "mode"
}
test_release_dir_not_writable_by_workspace_mode() {
    _app private; _gitws f=x; chmod 777 "$(dp_workspace)"
    local rel; rel=$(dp_release_new "$(dp_workspace)" "$GITSHA")
    assert_eq 755 "$(stat -c %a "$rel")" "release dir mode"
}
test_release_env_replaces_committed_symlink() {
    _app private; _gitws f=x; mkdir -p "$DP_APPS_DIR/shop"; echo SECRET=v >"$DP_APPS_DIR/shop/.env"
    echo keep >"$T/victim"; ln -s "$T/victim" "$(dp_workspace)/.env"
    command git -C "$(dp_workspace)" add -A; command git -C "$(dp_workspace)" -c user.email=t@t -c user.name=t commit -qm link
    GITSHA=$(command git -C "$(dp_workspace)" rev-parse HEAD)
    local rel; rel=$(dp_release_new "$(dp_workspace)" "$GITSHA")
    assert_false notlink test -L "$rel/.env"; assert_eq keep "$(cat "$T/victim")" "target untouched"; assert_eq SECRET=v "$(cat "$rel/.env")" "env"
}
test_release_name_is_utc() {
    _app private; _gitws f=x
    local rel; rel=$(TZ=Asia/Bangkok dp_release_new "$(dp_workspace)" "$GITSHA")
    assert_eq "$(date -u +%Y%m%d-%H)" "$(basename "$rel" | cut -c1-11)" "UTC stamp"
}
test_git_is_hardened() {
    _app private; dp_git /ws rev-parse HEAD
    assert_contains "$(cat "$T/git.log")" "core.hooksPath=/dev/null" "no hooks"
    assert_contains "$(cat "$T/git.log")" "core.fsmonitor=" "no fsmonitor"
}
test_git_runs_as_runner_user_when_present() {
    _app private; getent() { [[ $1 == passwd && $2 == gh-runner ]] && return 0; command getent "$@"; }
    dp_git /ws rev-parse HEAD
    assert_contains "$(cat "$T/runuser.log")" "runuser -u gh-runner -- git" "as gh-runner"
    assert_eq "" "$(cat "$T/git.log")" "not as root"
}
test_lock_wait_covers_worst_case() {
    DP_BUILD_TIMEOUT=1200 DP_WAIT=120
    local w; w=$(_dp_lock_wait); assert_true enough test "$w" -ge $(( 2 * 1200 + 2 * 120 ))
}
test_record_keeps_api_error() {
    CF_TUNNEL_ID=t1; _curl_reply() { echo '{"success":false,"errors":[{"message":"Invalid API Token"}]}'; }
    assert_false fails dp_cf_dns_del shop.example.com; assert_eq "Invalid API Token" "$DP_CF_ERROR" "real reason"
}
test_cf_api_does_not_retry_post() {
    _curl_reply() { echo x >>"$T/tries"; return 28; }
    assert_false fails dp_cf_api POST /zones/z1/dns_records '{}'
    assert_eq 1 "$(wc -l <"$T/tries")" "one try"
}
test_dns_add_rechecks_after_failed_post() {
    CF_TUNNEL_ID=t1
    _curl_reply() { case "$*" in *"/zones?"*) echo '{"success":true,"result":[{"id":"z1","name":"example.com"}]}';;
        *"-X POST"*) touch "$T/posted"; return 28;;
        *"dns_records?name"*) if [[ -f $T/posted ]]; then echo '{"success":true,"result":[{"id":"r1","content":"t1.cfargotunnel.com","comment":"server-manager"}]}'
                              else echo '{"success":true,"result":[]}'; fi;; esac; }
    assert_true ok dp_cf_dns_add shop.example.com
}
test_dns_del_needs_our_comment() {
    CF_TUNNEL_ID=t1; _dns_reply t1.cfargotunnel.com ""
    dp_cf_dns_del shop.example.com
    assert_not_contains "$(cat "$T/curl.log")" "-X DELETE" "hand-made record kept"
}
test_disconnect_reports_tunnel_delete_failure() {
    _cf_ready_stub
    _curl_reply() { case "$*" in *"-X DELETE"*cfd_tunnel*) echo '{"success":false,"errors":[{"message":"tunnel has active connections"}]}';;
        *) echo '{"success":true,"result":[]}';; esac; }
    assert_false fails dp_cf_disconnect yes
    assert_contains "$DP_CF_ERROR" "tunnel has active connections" "reason"; assert_contains "$DP_CF_ERROR" "Cloudflare dashboard" "what to do"
    assert_false conf_gone test -e "$DP_CF_CONF"
}
test_need_git_installs_when_missing() {
    _dp_have() { [[ $1 != git ]]; }; apt-get() { echo "apt-get $*" >>"$T/apt.log"; }
    dp_need_git; assert_contains "$(cat "$T/apt.log")" "install -y git" "installed"
}
test_deploy_checkout_without_git_history() {
    _deployable shop; _git_reply() { case "$*" in *"rev-parse HEAD"*) return 128;; esac; return 0; }
    assert_false fails dp_deploy shop; assert_contains "$(cat "$T/tg.log")" "has no git history" "reason"
}
test_mask_streams_lines() {
    mkdir -p "$DP_APPS_DIR/shop"; echo 'K=secretvalue' >"$DP_APPS_DIR/shop/.env"
    local t0=$SECONDS first
    first=$( { echo a; sleep 3; echo b; } | dp_mask shop | { read -r l; echo "$l $(( SECONDS - t0 ))"; cat >/dev/null; } )
    assert_eq a "${first% *}" "line"; assert_true early test "${first#* }" -lt 2
}
test_mask_version_probe_leaves_input() {
    mkdir -p "$DP_APPS_DIR/shop"; echo 'K=secretvalue' >"$DP_APPS_DIR/shop/.env"
    awk() { if [[ $1 == -W ]]; then cat >/dev/null; return 1; fi; command awk "$@"; }   # an awk without -W
    assert_eq "x=***" "$(echo x=secretvalue | dp_mask shop)" "log not swallowed"
}
test_override_db_skips_network_mode_services() {
    _app private shop; DP_NONET="sidecar"
    local y; y=$(dp_override_text web sidecar)
    assert_not_contains "$y" "sidecar:" "no networks for network_mode service"
}
test_write_override_reads_network_mode() {
    _app private shop; mkdir -p "$T/rel"
    _docker_reply() { case "$*" in *"config --services"*) printf 'web\nsidecar\n';;
        *"config --format json"*) echo '{"services":{"web":{},"sidecar":{"network_mode":"service:web"}}}';; esac; return 0; }
    dp_write_override "$T/rel"
    assert_not_contains "$(cat "$DP_APPS_DIR/shop/compose.server.yml")" "sidecar:" "skipped"
}
test_quick_list() {
    _docker_reply() { [[ $1 == ps ]] && printf 'server-manager-quick-shop\nserver-manager-quick-blog\n'; return 0; }
    assert_eq $'blog\nshop' "$(dp_quick_list)" "names"
}
test_cf_connect_bad_token_shows_reason() {
    _curl_reply() { echo '{"success":false,"errors":[{"message":"Invalid API Token"}]}'; }
    dp_cf_connect newtoken; assert_eq "Invalid API Token" "$DP_CF_ERROR" "reason reaches the caller"
}
test_cf_connect_tunnel_step_error_shows_reason() {
    _curl_reply() { case "$*" in
        *tokens/verify*) echo '{"success":true,"result":{}}';;
        *"/zones?"*) echo '{"success":true,"result":[{"id":"z1","name":"example.com","account":{"id":"acc1"}}]}';;
        *) echo '{"success":false,"errors":[{"message":"Authentication error"}]}';; esac; }
    assert_false fails dp_cf_connect tok; assert_eq "Authentication error" "$DP_CF_ERROR" "tunnel step reason"
}

test_cf_menu_disconnect_shows_failure() {
    _cf_ready_stub
    _curl_reply() { case "$*" in *"-X DELETE"*cfd_tunnel*) echo '{"success":false,"errors":[{"message":"tunnel has active connections"}]}';;
        *) echo '{"success":true,"result":[]}';; esac; }
    ANSWERS=$'disconnect\nyes\nyes' dp_cf_menu
    assert_contains "$(cat "$T/ui.log")" "tunnel has active connections" "menu shows why"
    assert_not_contains "$(cat "$T/ui.log")" "Disconnected." "not reported as clean"
}
test_cf_menu_shows_running_test_links() {
    _docker_reply() { [[ $1 == ps ]] && printf 'server-manager-quick-shop\n'; return 0; }
    ANSWERS="" dp_cf_menu
    assert_contains "$(cat "$T/ui.log")" "Test links up: shop" "listed"
}
test_cf_status_shows_zone_error() {
    _cf_ready_stub
    _curl_reply() { echo '{"success":false,"errors":[{"message":"Authentication error"}]}'; }
    assert_contains "$(_dp_cf_status_text)" "could not ask Cloudflare: Authentication error" "reason"
}
test_host_check_reports_cloudflare_error() {
    _cf_ready_stub
    _curl_reply() { echo '{"success":false,"errors":[{"message":"Authentication error"}]}'; }
    assert_false refused _dp_host_free shop.example.com
    assert_contains "$(cat "$T/ui.log")" "Authentication error" "real reason"
    assert_not_contains "$(cat "$T/ui.log")" "not in a domain" "not the wrong reason"
}

test_add_app_needs_docker() {
    source /src/lib/modules/47-deploy/apps.sh; docker_state() { echo none; }
    ANSWERS=no dp_add_app; assert_eq 1 $? "stops"
    assert_not_contains "$(cat "$T/ui.log")" "Short name for the app" "asked nothing"
}
test_add_app_old_compose() {
    source /src/lib/modules/47-deploy/apps.sh; docker_need() { return 0; }
    _docker_reply() { [[ $* == "compose version --short" ]] && echo 2.20.0; return 0; }
    dp_add_app; assert_eq 1 $? "stops"
    assert_contains "$(cat "$T/ui.log")" "update Docker: Updates" "how to fix"
}

# --- Add app > From template ------------------------------------------------------------
test_add_from_template_fills_settings() {
    dp_runner_install() { echo "runner $*" >>"$T/calls"; }
    ANSWERS=$'\nme/shop\nfastapi\nnone\nno\nREGTOKEN'
    dp_add_from_template; assert_true loads dp_app_load shop
    assert_eq "me/shop main docker-compose.prod.yml" "$APP_REPO $APP_BRANCH $APP_COMPOSE" "repo"
    assert_eq "frontend 8080 /api/health" "$APP_SERVICE $APP_PORT $APP_HEALTH_PATH" "service"
    assert_eq "none 18000" "$APP_MODE $APP_LOCAL_PORT" "mode and port"
    assert_eq "runner shop REGTOKEN" "$(cat "$T/calls")" "runner"
    assert_not_contains "$(cat "$T/ui.log")" "Save this file" "no workflow to copy"
    assert_contains "$(cat "$T/tg.log")" "App added: shop" "tg"
}
test_add_from_template_refuses_bad_repo_name() {
    ANSWERS=$'\nme/My.Shop\n<cancel>'
    dp_add_from_template; assert_eq 1 $? "stops"
    assert_contains "$(cat "$T/ui.log")" "small letters" "told why"
    assert_eq "" "$(dp_list_apps)" "nothing saved"
}
test_add_from_template_refuses_existing_name() {
    _mkapp shop none "" 1
    ANSWERS=$'\nyou/shop\n<cancel>'
    dp_add_from_template; assert_contains "$(cat "$T/ui.log")" "already exists" "msg"
    dp_app_load shop; assert_eq me/shop "$APP_REPO" "old app untouched"
}
test_add_from_template_tool_folder_hint() {
    dp_runner_install() { :; }
    SM_BASE_DIR=/srv/tools/sm ANSWERS=$'\nme/shop\nfastapi\nnone\nno\nTOK'
    dp_add_from_template; assert_contains "$(cat "$T/ui.log")" "SERVER_MANAGER_DIR = /srv/tools/sm" "hint"
}
test_add_from_template_no_hint_in_default_folder() {
    dp_runner_install() { :; }
    SM_BASE_DIR=/opt/server-manager ANSWERS=$'\nme/shop\nfastapi\nnone\nno\nTOK'
    dp_add_from_template; assert_true saved dp_app_load shop
    assert_not_contains "$(cat "$T/ui.log")" "SERVER_MANAGER_DIR" "no hint"
}
test_add_menu_picks_the_flow() {
    dp_add_from_template() { echo template >>"$T/calls"; }; dp_add_app() { echo other >>"$T/calls"; }
    ANSWERS=$'template\nother'
    dp_add_menu; dp_add_menu; assert_eq $'template\nother' "$(cat "$T/calls")" "calls"
}
test_help_explains_the_template() { assert_contains "$(dp_help_text)" "STARTING FROM THE TEMPLATE" "help"; }

test_networks_made_by_another_deploy_meanwhile() {   # two apps deploying at the same time
    APP_DB="" ; _docker_reply() {
        case "$1 $2" in
            "network inspect") [[ -f $T/made ]] ;;
            "network create")  touch "$T/made"; return 1 ;;   # the other deploy was first
        esac; }
    assert_true "network is there" dp_ensure_networks
}
test_networks_real_failure_is_reported() {
    APP_DB="" ; _docker_reply() { return 1; }
    dp_ensure_networks; assert_eq 1 $? "fails"; assert_contains "$DP_REASON" "could not create" "reason"
}

# --- Create app: repo on GitHub + first deploy ----------------------------------------------
# _gh_stub  - a small GitHub: $T/repo exists once the repo was made; _gh_override answers first
_gh_stub() {
    SM_BASE_DIR=/opt/server-manager
    _gh_override() { return 1; }
    _curl_reply() {
        local m=GET url a prev=""
        for a in "$@"; do [[ $prev == -X ]] && m=$a; prev=$a; [[ $a == https://* ]] && url=$a; done
        url=${url#https://api.github.com}
        [[ " $* " == *" --data @- "* ]] && cat >"$T/body"
        echo "$m $url $(cat "$T/body" 2>/dev/null)" >>"$T/gh.log"; rm -f "$T/body"
        _gh_override "$m" "$url" && return 0
        case "$m $url" in
            "GET /user") printf '{"login":"me"}\n200' ;;
            "GET /repos/me/shop") if [[ -f $T/repo ]]; then printf '{"full_name":"me/shop","template_repository":{"full_name":"%s"}}\n200' "$(cat "$T/repo")"
                                  else printf '{"message":"Not Found"}\n404'; fi ;;
            "GET /repos/ChaleeLuna/"*) printf '{"is_template":true}\n200' ;;
            "POST /repos/ChaleeLuna/"*/generate) url=${url#/repos/}; echo "${url%/generate}" >"$T/repo"; printf '{"full_name":"me/shop"}\n201' ;;
            "GET /repos/me/shop/branches/main") printf '{"name":"main"}\n200' ;;
            "POST /repos/me/shop/actions/runners/registration-token") printf '{"token":"REGTOKEN"}\n201' ;;
            "GET /repos/me/shop/actions/workflows/deploy.yml/runs"*) printf '{"workflow_runs":[{"status":"queued","conclusion":null}]}\n200' ;;
            PUT*) printf '\n204' ;;
            *) printf '{}\n200' ;;
        esac
    }
    dp_runner_state() { [[ -f $T/runner.on ]] && echo running || echo "not installed"; }
    # the runner picks the waiting job up and deploys
    dp_runner_install() { echo "runner $*" >>"$T/calls"; touch "$T/runner.on"; _fake_deploy; }
    _fake_deploy() { mkdir -p "$DP_SRV/shop/releases/r1"; ln -sfn "$DP_SRV/shop/releases/r1" "$DP_SRV/shop/current"
        printf '==> Building\n==> OK: url\n' >"$STATE_DIR/deploy-shop.log"; printf 'now\tshop\tabc1234\tOK\turl\n' >>"$DP_HISTORY"; }
    dp_reachable() { return 0; }
}
_gh_log() { cat "$T/gh.log" 2>/dev/null; }

test_create_app_does_everything() {
    _gh_stub; _cf_ready_stub; dp_cf_zone_for() { echo z1; }
    db_need_running() { return 0; }; db_create_user() { printf 'PW12345678'; }
    ANSWERS=$'shop\nghp_SECRETTOKEN\nnode\npublic\nshop.example.com\nyes\nyes'
    dp_create_app; assert_eq 0 $? "ok"
    assert_true conf dp_app_load shop
    assert_eq "me/shop main frontend 8080 /api/health" "$APP_REPO $APP_BRANCH $APP_SERVICE $APP_PORT $APP_HEALTH_PATH" "settings"
    assert_eq "public shop.example.com shop" "$APP_MODE $APP_HOST $APP_DB" "online and database"
    assert_contains "$(_gh_log)" "POST /repos/ChaleeLuna/web-app-template-node/generate" "chosen template"
    assert_contains "$(_gh_log)" '"private":true' "private repo"
    assert_contains "$(_gh_log)" "PUT /repos/me/shop/vulnerability-alerts" "alerts on"
    assert_eq "runner shop REGTOKEN" "$(cat "$T/calls")" "runner"
    assert_contains "$(cat "$T/ui.log")" "https://shop.example.com" "address"
    assert_contains "$(cat "$T/ui.log")" "git clone https://github.com/me/shop.git" "clone line"
}
test_create_app_never_leaks_the_token() {
    _gh_stub; ANSWERS=$'shop\nghp_SECRETTOKEN\nfastapi\nnone\nno\nyes'
    dp_create_app >"$T/out"; assert_true made dp_app_load shop
    assert_eq "" "$(grep -rl SECRETTOKEN "$T" | grep -v '/answers$')" "in no file, log or command line"
    assert_eq "" "${DP_GH_TOKEN:-}" "forgotten"
}
test_create_app_no_confirm_makes_nothing() {
    _gh_stub; db_need_running() { return 0; }; db_create_user() { echo made >>"$T/calls"; printf x; }
    ANSWERS=$'shop\nghp_T\nfastapi\nnone\nyes\nno'
    dp_create_app; assert_eq 1 $? "stopped"
    assert_not_contains "$(_gh_log)" "POST" "nothing on GitHub"; assert_eq "" "$(dp_list_apps)" "nothing here"
    assert_false "no database" test -e "$T/calls"
}
test_create_app_bad_token() {
    _gh_stub; _gh_override() { printf '{"message":"Bad credentials"}\n401'; }
    ANSWERS=$'shop\nghp_T'; dp_create_app; assert_eq 1 $? "stops"
    assert_contains "$(cat "$T/ui.log")" "expired" "says why"; assert_eq "" "$(dp_list_apps)" "nothing saved"
}
test_create_app_names_the_missing_permission() {
    _gh_stub
    _gh_override() { [[ $2 == */registration-token ]] || return 1
        printf 'HTTP/2 403\r\nX-Accepted-GitHub-Permissions: administration=write\r\n' >"$DP_GH_HEADERS"; printf '{"message":"Resource not accessible"}\n403'; }
    ANSWERS=$'shop\nghp_T\nfastapi\nnone\nno\nyes'; dp_create_app >"$T/out"; assert_eq 1 $? "stops"
    assert_contains "$(cat "$T/ui.log")" "administration=write" "which"
    assert_contains "$(cat "$T/ui.log")" "same name" "how to go on"
    assert_true "settings kept" dp_app_load shop
}
test_create_app_continues_where_it_stopped() {
    _gh_stub; _mkapp shop none "" 8080; echo ChaleeLuna/web-app-template >"$T/repo"
    ANSWERS=$'shop\nyes\nghp_T'; dp_create_app >"$T/out"; assert_eq 0 $? "finishes"
    assert_not_contains "$(_gh_log)" "/generate" "repo not made twice"; assert_eq "runner shop REGTOKEN" "$(cat "$T/calls")" "goes on"
}
test_create_app_refuses_a_deployed_app() {
    _gh_stub; _mkapp shop none "" 8080; _fake_deploy
    ANSWERS=$'shop\n<cancel>'; dp_create_app; assert_eq 1 $? "stops"
    assert_contains "$(cat "$T/ui.log")" "already exists" "why"; assert_eq "" "$(_gh_log)" "GitHub not asked"
}
test_create_app_refuses_someone_elses_repo() {
    _gh_stub; echo other/thing >"$T/repo"
    ANSWERS=$'shop\nghp_T'; dp_create_app; assert_eq 1 $? "stops"
    assert_contains "$(cat "$T/ui.log")" "not made from" "why"; assert_eq "" "$(dp_list_apps)" "nothing saved"
}
test_create_app_starts_a_run_when_none_waits() {
    _gh_stub; dp_runner_install() { touch "$T/runner.on"; }
    _gh_override() { case "$1 $2" in
        "GET "*/deploy.yml/runs*) printf '{"workflow_runs":[]}\n200' ;;
        "POST "*/dispatches) _fake_deploy; printf '{}\n200' ;;
        *) return 1 ;; esac; }
    ANSWERS=$'shop\nghp_T\nfastapi\nnone\nno\nyes'; dp_create_app >"$T/out"; assert_eq 0 $? "deployed"
    assert_contains "$(_gh_log)" 'dispatches {"ref":"main"}' "started"
}
test_create_app_failed_deploy_is_a_failure() {
    _gh_stub; _fake_deploy() { echo "FAILED: build failed" >"$STATE_DIR/deploy-shop.log"; printf 'now\tshop\tabc1234\tBUILD-FAILED\tbuild failed\n' >>"$DP_HISTORY"; }
    ANSWERS=$'shop\nghp_T\nfastapi\nnone\nno\nyes'; dp_create_app >"$T/out"; assert_eq 1 $? "fails"
    assert_contains "$(cat "$T/ui.log")" "build failed" "why"; assert_not_contains "$(cat "$T/ui.log")" "git clone" "no success screen"
}
test_create_app_job_that_never_reached_the_tool() {
    _gh_stub; dp_runner_install() { touch "$T/runner.on"; }
    _gh_override() { [[ $2 == */deploy.yml/runs* ]] || return 1
        if [[ -f $T/asked ]]; then printf '{"workflow_runs":[{"status":"completed","conclusion":"failure","html_url":"https://github.com/me/shop/actions/runs/7"}]}\n200'
        else touch "$T/asked"; printf '{"workflow_runs":[{"status":"queued"}]}\n200'; fi; }
    ANSWERS=$'shop\nghp_T\nfastapi\nnone\nno\nyes'; dp_create_app >"$T/out"; assert_eq 1 $? "fails, does not hang"
    assert_contains "$(cat "$T/ui.log")" "actions/runs/7" "where to look"
}
test_create_app_online_failure_is_told() {
    _gh_stub; _fake_deploy() { mkdir -p "$DP_SRV/shop"; ln -sfn x "$DP_SRV/shop/current"; echo "==> Running, but going online FAILED: Invalid API Token" >"$STATE_DIR/deploy-shop.log"; printf 'now\tshop\tabc1234\tOK\turl\n' >>"$DP_HISTORY"; }
    ANSWERS=$'shop\nghp_T\nfastapi\nnone\nno\nyes'; dp_create_app >"$T/out"; assert_eq 1 $? "fails"
    assert_contains "$(cat "$T/ui.log")" "Invalid API Token" "why"; assert_contains "$(cat "$T/ui.log")" "Deploy > Deploy again" "how to go on"
}
test_create_app_private_needs_login() {
    _gh_stub; dp_ts_installed() { return 0; }; dp_ts_dnsname() { return 1; }
    ANSWERS=$'shop\nghp_T\nfastapi\nprivate'; dp_create_app; assert_eq 1 $? "stops"
    assert_contains "$(cat "$T/ui.log")" "Tailscale > Log in" "what to do"; assert_not_contains "$(_gh_log)" "POST" "nothing made"
}
test_create_app_sets_the_tool_folder() {
    _gh_stub; _gh_early_run; SM_BASE_DIR=/srv/sm; ANSWERS=$'shop\nghp_T\nfastapi\nnone\nno\nyes'
    dp_create_app >"$T/out"; assert_contains "$(_gh_log)" 'POST /repos/me/shop/actions/variables {"name":"SERVER_MANAGER_DIR","value":"/srv/sm"}' "variable"
}
# _gh_early_run  - GitHub queued a run when the repo was made, before the variable: $T/early holds
# its status; $T/late = number of lists it is still missing from; a cancel ends it one list later
_gh_early_run() {
    echo "${1:-queued}" >"$T/early"
    DP_BUILD_TIMEOUT=-590       # wait about 10 s for a deploy that never comes, not 30 minutes
    _gh_override() {
        local st; case "$1 $2" in
            "GET /repos/me/shop/actions/workflows/deploy.yml/runs"*)
                if [[ -s $T/late ]]; then sed -i 1d "$T/late"; printf '{"workflow_runs":[]}\n200'; return 0; fi
                st=$(cat "$T/early"); [[ $st != cancelling ]] || { echo completed >"$T/early"; st=queued; }
                printf '{"workflow_runs":[{"status":"%s","conclusion":null,"html_url":"https://github.com/me/shop/actions/runs/7"}]}\n200' "$st" ;;
            "POST /repos/me/shop/actions/runs/7/cancel") echo cancelling >"$T/early"; printf '{}\n202' ;;
            "POST /repos/me/shop/actions/workflows/deploy.yml/dispatches") _fake_deploy; printf '\n204' ;;
            *) return 1 ;;
        esac; }
    dp_runner_install() { echo "runner sees $(cat "$T/early")" >>"$T/calls"; touch "$T/runner.on"; }
}
test_create_app_replaces_the_run_made_before_the_variable() {
    _gh_stub; _gh_early_run; SM_BASE_DIR=/srv/sm; ANSWERS=$'shop\nghp_T\nfastapi\nnone\nno\nyes'
    dp_create_app >"$T/out"; assert_eq 0 $? "ok"
    assert_contains "$(_gh_log)" "POST /repos/me/shop/actions/runs/7/cancel" "old run cancelled"
    assert_eq "runner sees completed" "$(cat "$T/calls")" "gone before the runner comes"
    assert_contains "$(_gh_log)" 'dispatches {"ref":"main"}' "new run"
}
test_create_app_waits_for_the_early_run_to_show_up() {
    _gh_stub; _gh_early_run; printf '1\n2\n' >"$T/late"; SM_BASE_DIR=/srv/sm; ANSWERS=$'shop\nghp_T\nfastapi\nnone\nno\nyes'
    dp_create_app >"$T/out"; assert_eq 0 $? "ok"
    assert_contains "$(_gh_log)" "runs/7/cancel" "old run cancelled"
}
test_create_app_keeps_the_run_in_the_default_folder() {
    _gh_stub; SM_BASE_DIR=/opt/server-manager; ANSWERS=$'shop\nghp_T\nfastapi\nnone\nno\nyes'
    dp_create_app >"$T/out"; assert_eq 0 $? "ok"
    assert_not_contains "$(_gh_log)" "/cancel" "not cancelled"; assert_not_contains "$(_gh_log)" "/dispatches" "no second run"
}
test_cancel_waiting_leaves_a_started_run() {
    _gh_stub; _gh_early_run in_progress
    assert_true "fine" dp_gh_cancel_waiting me/shop; assert_not_contains "$(_gh_log)" "/cancel" "not cancelled"
}
test_cancel_waiting_reports_a_refusal() {
    _gh_stub; _gh_early_run
    eval "_early$(declare -f _gh_override)"
    _gh_override() { [[ $2 != */cancel ]] || { printf '{"message":"Resource not accessible"}\n403'; return 0; }; _early_gh_override "$@"; }
    dp_gh_cancel_waiting me/shop; assert_eq 1 $? "fails"; assert_contains "$DP_GH_ERROR" "403" "why"
}
test_create_app_offers_test_link_without_domain() {
    _gh_stub; dp_quick_start() { echo https://x.trycloudflare.com; }
    ANSWERS=$'shop\nghp_T\nfastapi\npublic\nno\nyes\nyes'; dp_create_app >"$T/out"
    assert_contains "$(cat "$T/ui.log")" "https://x.trycloudflare.com" "link shown"
}

test_create_app_waits_while_a_new_repo_is_refused() {   # GitHub can answer 403 for a repo it just made
    _gh_stub
    _gh_override() { [[ $2 == */branches/main ]] || return 1
        echo x >>"$T/tries"; (( $(wc -l <"$T/tries") < 4 )) || return 1
        printf '{"message":"Resource not accessible by personal access token"}\n403'; }
    ANSWERS=$'shop\nghp_T\nfastapi\nnone\nno\nyes'; dp_create_app >"$T/out"; assert_eq 0 $? "goes on"
}
test_create_app_says_why_on_the_run_screen() {
    _gh_stub; _gh_override() { [[ $2 == */branches/main ]] && printf '{"message":"Resource not accessible"}\n403'; }
    ANSWERS=$'shop\nghp_T\nfastapi\nnone\nno\nyes'; dp_create_app >"$T/out"; assert_eq 1 $? "gives up in the end"
    assert_contains "$(cat "$T/out")" "STOPPED: GitHub repo: the repo was made" "on the run screen"
    assert_contains "$(cat "$T/ui.log")" "GitHub said 403: Resource not accessible" "GitHub's reason is kept"
}

test_menu_calls_it_deploy_again() {
    ui_menu() { printf '%s\n' "$@" >>"$T/menu.log"; return 1; }
    dp_menu; assert_contains "$(cat "$T/menu.log")" "Deploy again - " "menu item"
    assert_eq "" "$(grep -rn "Deploy now" /src/lib)" "old name is gone"
}

# --- list apps, .env variables ------------------------------------------------------------
_env() { mkdir -p "$DP_APPS_DIR/shop"; F=$DP_APPS_DIR/shop/.env; printf '%s\n' "$@" >"$F"; chmod 600 "$F"; }
_cat() { tr '\n' '|' <"$F"; }
test_env_list_hides_values() {
    _env '# note' 'A=1' 'export B="two words" # c' '' "C='x#y'" 'EMPTY=' 'not a line' 'A=12345678' 'KEY="-----BEGIN' 'MID=inside' 'END-----"' 'D=v # c'
    assert_eq "A 8 characters|B 9 characters|C 3 characters|EMPTY empty|KEY several lines|D 1 character|" "$(dp_env_list "$F" | tr '\t\n' ' |')" "names only"
    assert_eq "two words" "$(dp_env_get "$F" B)" "get"; assert_eq 12345678 "$(dp_env_get "$F" A)" "the last one counts"
    assert_false "several lines" dp_env_get "$F" KEY
    assert_eq "" "$(dp_env_list "$T/none")" "no file"
}
test_env_set_keeps_the_rest() {
    _env '# note' 'A=1' 'B=2' '' 'A=3'
    assert_true set dp_env_set "$F" A new; assert_eq "# note|B=2||A=new|" "$(_cat)" "in its place, once"
    dp_env_set "$F" C 'last'; assert_eq "# note|B=2||A=new|C=last|" "$(_cat)" "new at the end"
    assert_eq 600 "$(stat -c %a "$F")" "private"; assert_eq ".env" "$(ls -A "$DP_APPS_DIR/shop")" "nothing left beside it"
    dp_env_del "$F" B; assert_eq "# note||A=new|C=last|" "$(_cat)" "deleted"
    _env 'K="a' 'B=not a variable' 'c"' 'Z=1'; dp_env_set "$F" K short; assert_eq "K=short|Z=1|" "$(_cat)" "several lines replaced whole"
    dp_env_del "$F" K; dp_env_del "$F" Z; assert_eq "" "$(_cat)" "empty at the end"
    printf 'A=1' >"$F"; dp_env_set "$F" B 2; assert_eq "A=1|B=2|" "$(_cat)" "last line without an end"
}
test_env_values_survive() {
    _env ''; local v
    for v in 'plain-1.2/x' 'with space' 'pa$$word' 'a#b' 'x #y' '#start' "it's" 'say "hi"' 'back\slash' '&amp;' 'ก ข' 'a=b=c' '*' '\1\n' ''; do
        assert_true "set $v" dp_env_set "$F" V "$v"; assert_eq "$v" "$(dp_env_get "$F" V)" "same: $v"
    done
    for v in "it's \$5" "a'b\\c" "'\""; do assert_false "refused $v" dp_env_set "$F" V "$v"; done
    assert_eq "" "$(dp_env_get "$F" V)" "a refused value changes nothing"
    for v in '' 1A 'A B' 'A=B' 'A-B' $'A\nB'; do assert_false "name $v" dp_env_set "$F" "$v" x; done
}
# --- .env follows the repo's .env.example -----------------------------------------------------
_ex() { X=$T/example; printf '%s\n' "$@" >"$X"; }
test_env_sync_adds_only_what_is_missing() {
    _env '# mine' 'A=1' '' 'OWN="kept as is" # c' 'EMPTY='
    _ex '# example' 'A=other' '# OFF=1' 'EMPTY=filled' 'export B=two # why' 'C="x y"' 'D=' 'E="l1' 'A2=inside' 'l3"'
    assert_true sync dp_env_sync "$X" "$F"
    assert_eq '# mine|A=1||OWN="kept as is" # c|EMPTY=|export B=two # why|C="x y"|D=|E="l1|A2=inside|l3"|' "$(_cat)" "old lines untouched, new ones at the end"
    assert_eq 600 "$(stat -c %a "$F")" "private"
    local before; before=$(stat -c %i "$F"); dp_env_sync "$X" "$F"; assert_eq "$before" "$(stat -c %i "$F")" "nothing written the second time"
}
test_env_sync_leaves_known_secrets_empty() {
    _env 'A=1'
    _ex 'JWT_SECRET=dev' 'api_key="abc"' 'DB_PASSWORD=postgres' 'BOT_TOKEN=123' 'HOST=<your host>' 'NAME=change-me' 'MAIL=your-mail@x.io' \
        'DATABASE_URL=postgresql://app:app@db:5432/app' 'CACHE_URL=redis://cache:6379' 'TOKEN_TTL=15m' 'MAX_TOKENS=4096' 'PASSWORD_MIN_LENGTH=8'
    dp_env_sync "$X" "$F"
    assert_eq 'A=1|JWT_SECRET=|api_key=|DB_PASSWORD=|BOT_TOKEN=|HOST=|NAME=|MAIL=|DATABASE_URL=|CACHE_URL=redis://cache:6379|TOKEN_TTL=15m|MAX_TOKENS=4096|PASSWORD_MIN_LENGTH=8|' "$(_cat)" "secrets and placeholders empty, settings copied"
}
test_env_sync_odd_files() {
    _env 'A=1'
    assert_true "no example" dp_env_sync "$T/none" "$F"; assert_eq "A=1|" "$(_cat)" "unchanged"
    echo 'STOLEN=x' >"$T/other"; ln -s "$T/other" "$T/link"; dp_env_sync "$T/link" "$F"; assert_eq "A=1|" "$(_cat)" "a link is not followed"
    _ex 'COMPOSE_PROJECT_NAME=dev' 'DOCKER_HOST=tcp://x' 'B=2'; dp_env_sync "$X" "$F"; assert_eq "A=1|B=2|" "$(_cat)" "nothing that steers docker"
    printf 'A=1' >"$F"; printf 'C=3\r\n' >"$X"; dp_env_sync "$X" "$F"; assert_eq "A=1|C=3|" "$(_cat)" "no line end, Windows line ends"
    _env 'A=1'; _ex 'B="never closed' 'C=3'; dp_env_sync "$X" "$F"; assert_eq "A=1|B=|" "$(_cat)" "open quote in the example"
    _env 'A="never closed'; _ex 'B=2'; dp_env_sync "$X" "$F"; assert_eq 'A="never closed|' "$(_cat)" "open quote in .env: left alone"
    rm -r "$DP_APPS_DIR/shop"; dp_env_sync "$X" "$F"; assert_eq "B=2|" "$(_cat)" "no .env yet"; assert_eq 600 "$(stat -c %a "$F")" "private"
}
test_release_env_follows_the_example() {
    _app private; _gitws f=x .env.example=NEW=1; _env 'K=v'
    echo 'UNCOMMITTED=1' >>"$(dp_workspace)/.env.example"
    local rel; rel=$(dp_release_new "$(dp_workspace)" "$GITSHA")
    assert_eq "K=v|NEW=1|" "$(_cat)" "kept for the next deploy"; assert_eq "K=v|NEW=1|" "$(tr '\n' '|' <"$rel/.env")" "used by this one"
}
test_release_stops_when_env_cannot_be_saved() {
    _app private; _gitws f=x .env.example=NEW=1; _env 'K=v'; _dp_env_write() { cat >/dev/null; return 1; }
    assert_false stops dp_release_new "$(dp_workspace)" "$GITSHA"
    assert_eq "K=v|" "$(_cat)" ".env as it was"; assert_eq "" "$(ls "$DP_SRV/shop/releases")" "no half release"
}
test_deploy_tells_about_new_variables() {
    _deployable shop; _env 'K=topsecret1'; printf 'K=\nPORT_X=3000\nSESSION_SECRET=\n' >"$DEPLOY_WS/.env.example"
    dp_deploy shop >"$T/out"
    local want="new in .env from .env.example: PORT_X, SESSION_SECRET"
    assert_contains "$(cat "$T/out")" "$want" "output"; assert_contains "$(cat "$T/tg.log")" "$want" "telegram"
    assert_contains "$(cat "$T/tg.log")" "Without a value: SESSION_SECRET" "what to fill in"
    assert_eq 1 "$(grep -c '^⚠️' "$T/tg.log")" "a warning"
    : >"$T/tg.log"; dp_deploy shop >"$T/out"; assert_not_contains "$(cat "$T/out" "$T/tg.log")" "new in .env" "said once"
}
test_deploy_tells_about_new_variables_when_it_fails() {
    _deployable shop; echo 'SESSION_SECRET=' >"$DEPLOY_WS/.env.example"; dp_check_compose() { DP_REASON="SESSION_SECRET is missing"; return 1; }
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "Without a value: SESSION_SECRET" "telegram"
}
test_env_menu() {
    _mkapp shop none "" 3000; _env 'A=1' 'OLD=x'; mkdir -p "$DP_SRV/shop/releases/r1"; cp "$F" "$DP_SRV/shop/releases/r1/.env"
    APP_NAME=shop dp_set_current "$DP_SRV/shop/releases/r1"; dp_deploy() { echo "deploy $1" >>"$T/calls"; }
    ANSWERS=$'add\nbad name\nA\nNEW\n  s3cret value  \nv:A\nchange\n2\nv:OLD\ndelete\nyes\n\nyes'
    dp_env_menu shop
    assert_eq "A=2|NEW='s3cret value'|" "$(_cat)" "all three"
    assert_eq "deploy shop" "$(cat "$T/calls")" "offered once"
    local u; u=$(cat "$T/ui.log" "$LOG_FILE")
    assert_contains "$u" "letters, digits" "bad name"; assert_contains "$u" "already there" "same name"; assert_contains "$u" "still runs with the old values" "waiting"
    assert_not_contains "$u" "s3cret" "no value in the log"
}
test_env_menu_without_change_or_deploy() {
    _mkapp shop none "" 3000; _env 'A=1'; dp_deploy() { echo x >>"$T/calls"; }
    ANSWERS=$'v:A\nchange\n<cancel>\n'; dp_env_menu shop; assert_not_contains "$(cat "$T/ui.log")" "Saved" "nothing changed"
    rm "$T/answers"; ANSWERS=$'v:A\nchange\n2\n'; dp_env_menu shop
    assert_contains "$(cat "$T/ui.log")" "first deploy of shop" "never deployed"; assert_false "no deploy" test -e "$T/calls"
}
_two_apps() {
    _mkapp shop private "" 3000; _mkapp blog none "" 3000; mkdir -p "$DP_SRV/shop/releases/20261229-100000-abcdef1"
    APP_NAME=shop dp_set_current "$DP_SRV/shop/releases/20261229-100000-abcdef1"
    printf '2026-12-29 10:00:00\tshop\tabcdef1\tFAILED\tno answer on port 18000/\n' >"$DP_HISTORY"
    docker_state() { echo "${DS:-ready}"; }
    _docker_reply() { case $1 in ps) echo c1 ;; inspect) echo "/sm-shop-web-1|${CT:-running|false|0|false|healthy}|always|sm-shop|web|img" ;; esac; }
    ui_menu() { shift; printf '%s\n' "$@" >>"$T/menu.log"; local a; a=$(_answer); [[ -n $a ]] && printf '%s' "$a"; }
}
test_list_apps_shows_state() {
    _two_apps; ANSWERS=$'shop\n@again\n'; dp_list_menu
    local m; m=$(cat "$T/menu.log")
    assert_contains "$m" "2 app(s), 1 online. Choose" "count"
    assert_contains "$m" "shop             online        private · 2026-12-29 10:00 FAILED" "online"
    assert_contains "$m" "blog             not deployed  none" "new"
    local u; u=$(cat "$T/ui.log")
    assert_contains "$u" "TEXT App: shop" "details"; assert_contains "$u" "no answer on port" "why the last deploy failed"
    assert_contains "$u" "web            running, healthy" "containers"; assert_contains "$u" "Version    : abcdef1" "version"
}
test_list_apps_problems() {
    _two_apps; CT='exited|false|1|false|' ANSWERS=""; dp_list_menu
    assert_contains "$(cat "$T/menu.log")" "0 online, 1 with a PROBLEM" "down"
    CT='exited|false|137|true|'; assert_contains "$(dp_status_text shop)" "exited (code 137, out of memory)" "why"
    DS=stopped; assert_contains "$(dp_status_text shop)" "Docker is not running" "docker stopped"
}
test_list_apps_empty() { dp_list_menu; assert_contains "$(cat "$T/ui.log")" "no app yet" "says so"; }

# --- lists instead of typing ---------------------------------------------------------------
# a GitHub with two repos; the real docker is not there, so _docker_reply gives the parsed file
_gh_lists() {
    _gh_stub
    _gh_override() {
        case "$1 $2" in
            "POST /graphql") printf '%s\n200' '{"data":{"viewer":{"repositories":{"pageInfo":{"hasNextPage":false,"endCursor":"x"},"nodes":[
                {"nameWithOwner":"me/My.Shop","isPrivate":true,"isArchived":false,"pushedAt":"2026-12-28T01:02:03Z","templateRepository":null},
                {"nameWithOwner":"me/shop","isPrivate":true,"isArchived":false,"pushedAt":"2026-12-20T01:02:03Z","templateRepository":{"nameWithOwner":"ChaleeLuna/web-app-template"}},
                {"nameWithOwner":"me/old","isPrivate":true,"isArchived":true,"pushedAt":null,"templateRepository":null}, null]}}}}' ;;
            "GET /repos/me/My.Shop") printf '{"default_branch":"trunk"}\n200' ;;
            "GET /repos/me/My.Shop/branches?per_page=100") printf '[{"name":"dev"},{"name":"trunk"},{"name":"a;b"}]\n200' ;;
            "GET /repos/me/My.Shop/git/trees/trunk?recursive=1") printf '%s\n200' '{"tree":[{"type":"blob","path":"x/compose.yaml"},{"type":"blob","path":"docker-compose.yml"},{"type":"blob","path":"docker-compose.prod.yml"},{"type":"blob","path":"README.md"}]}' ;;
            "GET /repos/me/My.Shop/contents/docker-compose.prod.yml?ref=trunk") printf '{"content":"%s"}\n200' "$(printf 'services: {}' | base64)" ;;
            "GET /repos/me/My.Shop/contents/web/Dockerfile?ref=trunk") printf '{"content":"%s"}\n200' "$(printf 'FROM x\nEXPOSE 3000/tcp 9229\n' | base64)" ;;
            "POST /repos/me/My.Shop/actions/runners/registration-token") [[ -z ${NO_ADMIN:-} ]] && printf '{"token":"REGTOKEN"}\n201' || printf '{"message":"no"}\n403' ;;
            *) return 1 ;;
        esac; }
    _docker_reply() {
        [[ $* == *"config --no-interpolate"* ]] || return 0
        local d; d=$(sed -E 's/.*--project-directory ([^ ]+).*/\1/' <<<"$*"); echo "$d" >"$T/src"
        [[ -f $d/docker-compose.prod.yml ]] || return 1
        printf '{"services":{"api":{"image":"x","expose":["8000"],"ports":["${P}:8001",{"target":80}],"healthcheck":{"test":["CMD","wget","http://127.0.0.1:8002/"]}},"web":{"build":{"context":"%s/web","dockerfile":"Dockerfile"}}}}' "$d"; }
    dp_runner_install() { echo "runner $*" >>"$T/calls"; }
    ui_menu() { printf 'MENU %s\n' "$2" >>"$T/ui.log"; shift 2; printf '%s\n' "$@" "=" >>"$T/menu.log"; local a; a=$(_answer); [[ -n $a ]] || return 1; printf '%s' "$a"; }
}
test_add_app_from_lists() {
    _gh_lists; ANSWERS=$'ghp_SECRETTOKEN\nme/My.Shop\n\ntrunk\ndocker-compose.prod.yml\nweb\n3000\nnone\nno'
    dp_add_app; assert_eq 0 $? "ok"; assert_true saved dp_app_load my-shop
    assert_eq "me/My.Shop trunk docker-compose.prod.yml web 3000" "$APP_REPO $APP_BRANCH $APP_COMPOSE $APP_SERVICE $APP_PORT" "settings"
    local m; m=$(paste -sd'|' "$T/menu.log")
    assert_contains "$m" "me/My.Shop|private, last push 2026-12-28|me/shop|private, last push 2026-12-20|...|" "repos, no archived one"
    assert_contains "$m" "=|trunk|default branch|dev||...|" "branches, default first, a bad name left out"
    assert_contains "$m" "=|docker-compose.prod.yml||docker-compose.yml||x/compose.yaml||...|" "compose files"
    assert_contains "$m" "=|api|image x|web|built from the repo|...|" "services"
    assert_contains "$m" "=|3000||9229||...|" "ports from the Dockerfile"
    assert_eq "runner my-shop REGTOKEN" "$(cat "$T/calls")" "runner token fetched"
    assert_eq "" "$(grep -rl SECRETTOKEN "$T" | grep -v '/answers$')" "token in no file, log or command line"
    assert_false "nothing left behind" test -e "$(cat "$T/src")"
}
test_add_app_ports_of_every_kind() {
    _gh_lists; ANSWERS=$'ghp_T\nme/My.Shop\n\ntrunk\ndocker-compose.prod.yml\napi\n8000\nnone\nno'
    dp_add_app; assert_contains "$(paste -sd'|' "$T/menu.log")" "=|8001||80||8000||8002||...|" "published, long form, expose, health check"
}
test_add_app_runner_token_refused() {
    _gh_lists; NO_ADMIN=1 ANSWERS=$'ghp_T\nme/My.Shop\n\ntrunk\ndocker-compose.prod.yml\nweb\n3000\nnone\nno\nPASTED'
    dp_add_app; assert_eq "runner my-shop PASTED" "$(cat "$T/calls")" "asked as before"
}
test_add_app_bad_token_is_asked_again() {
    _gh_lists; _gh_override() { printf '{"message":"Bad credentials"}\n401'; }
    ANSWERS=$'ghp_BAD\n\nme/shop\nshop\nmain\ndocker-compose.prod.yml\nweb\n3000\nnone\nno\n'
    ui_menu() { return 1; }; dp_add_app
    assert_contains "$(cat "$T/ui.log")" "does not accept the token" "says why"
    assert_eq 2 "$(grep -c 'GitHub token, to choose' "$T/ui.log")" "asked twice"
    assert_contains "$(cat "$T/ui.log")" "Port web listens on" "then typed"
}
test_add_app_lists_fail_then_typed() {      # the repo list works, nothing else does
    _gh_lists; eval "_all() $(declare -f _gh_override | tail -n +2)"
    _gh_override() { [[ $2 == /graphql ]] && { _all "$@"; return; }; printf '{"message":"Nope"}\n403'; }
    unset -f ui_menu; ui_menu() { [[ $1 == Mode ]] && echo none || echo me/shop; }
    ANSWERS=$'ghp_T\nshop\n\n\nweb\n3000\nno\n'; dp_add_app; assert_true saved dp_app_load shop
    assert_eq "main docker-compose.prod.yml web 3000" "$APP_BRANCH $APP_COMPOSE $APP_SERVICE $APP_PORT" "typed"
    assert_contains "$(cat "$T/ui.log")" "could not be listed, so type it: GitHub said 403: Nope" "says why"
}
test_repo_list_error_in_a_200() {
    _gh_lists; _gh_override() { printf '{"data":null,"errors":[{"message":"Resource not accessible"}]}\n200'; }
    DP_GH_TOKEN=x; dp_gh_repos; assert_eq 1 $? "fails"; assert_contains "$DP_GH_ERROR" "Resource not accessible" "reason"
}
test_repo_list_pages() {
    _gh_lists; _gh_override() { local n; n=$(grep -c graphql "$T/gh.log")
        printf '{"data":{"viewer":{"repositories":{"pageInfo":{"hasNextPage":%s,"endCursor":"C%s"},"nodes":[{"nameWithOwner":"me/r%s"}]}}}}\n200' "$( ((n<3)) && echo true || echo false)" "$n" "$n"; }
    DP_GH_TOKEN=x; dp_gh_repos; assert_eq "me/r1 me/r2 me/r3" "$(cut -f1 <<<"$DP_GH_REPOS" | xargs)" "all pages"
    assert_contains "$(_gh_log)" '"c":"C2"' "goes on where it was"
}
test_add_from_template_lists_only_template_repos() {
    _gh_lists; ANSWERS=$'ghp_T\nme/shop\nnone\nno'
    dp_add_from_template; assert_true saved dp_app_load shop
    assert_eq "me/shop" "$(head -n1 "$T/menu.log")" "only that one"; assert_eq "..." "$(sed -n 3p "$T/menu.log")" "then typing"
    assert_eq "runner shop REGTOKEN" "$(cat "$T/calls")" "runner"
}
test_edit_service_from_the_running_release() {
    _gh_lists; _mkapp shop none "" 1; dp_online() { :; }
    mkdir -p "$DP_SRV/shop/releases/r1/web"; dp_app_load shop; dp_set_current "$DP_SRV/shop/releases/r1"
    : >"$DP_SRV/shop/releases/r1/docker-compose.prod.yml"; echo "expose 5000" >"$DP_SRV/shop/releases/r1/web/Dockerfile"
    ANSWERS=$'service\nweb\n5000\nno'; dp_edit_app shop; dp_app_load shop
    assert_eq "web 5000" "$APP_SERVICE $APP_PORT" "saved"; assert_contains "$(paste -sd'|' "$T/menu.log")" "|5000|" "port listed"
    assert_false "no GitHub call" test -e "$T/gh.log"
}
test_edit_branch_from_the_list() {
    _gh_lists; _mkapp shop none "" 1; sed -i 's#^APP_REPO=.*#APP_REPO=me/My.Shop#' "$DP_APPS_DIR/shop/app.conf"
    ANSWERS=$'branch\nghp_T\ndev\nno'; dp_edit_app shop; dp_app_load shop; assert_eq dev "$APP_BRANCH" "saved"
    assert_contains "$(paste -sd'|' "$T/menu.log")" "|trunk|default branch|dev|" "listed"
}
test_host_domain_is_chosen() {
    _cf_ready_stub; dp_cf_zone_for() { echo z1; }; APP_NAME=shop APP_HOST=""
    dp_cf_zones() { DP_CF_ZONES=$'z1 example.com\nz2 other.org'; }
    ANSWERS=$'other.org\nweb'; assert_eq web.other.org "$(_dp_ask_host)" "domain + name"
    dp_cf_zones() { DP_CF_ZONES="z1 example.com"; }
    rm "$T/answers"; ANSWERS=""; assert_eq shop.example.com "$(_dp_ask_host)" "one domain: not asked, the app's name offered"
    rm "$T/answers"; ANSWERS=@; assert_eq example.com "$(_dp_ask_host)" "the domain itself"
    rm "$T/answers"; ANSWERS=a.example.com; assert_eq a.example.com "$(_dp_ask_host)" "a full name works"
    rm "$T/answers"; APP_HOST=old.example.com ANSWERS=""; assert_eq old.example.com "$(_dp_ask_host)" "the name it has now is offered"
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
