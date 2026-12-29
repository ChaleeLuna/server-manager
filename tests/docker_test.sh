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
    DK_DAEMON_JSON=$T/daemon.json DK_WAIT=1
    DK_BIGLOG_MB=100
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

# --- Task 3: containers -------------------------------------------------------------------
_mkapp() { mkdir -p "$DP_APPS_DIR/$1"; printf 'APP_REPO=me/%s\nAPP_SERVICE=web\nAPP_PORT=3000\nAPP_MODE=private\n' "$1" >"$DP_APPS_DIR/$1/app.conf"; }
# _ct <state> <project>  - docker inspect answers for the container under test
_ct() { CT_STATE=$1 CT_PROJ=$2
    _docker_reply() { case "$1" in inspect) echo "$CT_STATE|$CT_PROJ";;
        logs) echo "key=secretvalue";;
        restart) echo "Cannot connect to the Docker daemon at unix:///var/run/docker.sock" >&2; return 1;; esac; return 0; }; }
test_owner_labels() {
    _mkapp shop
    assert_eq "Deploy: shop" "$(dk_owner x sm-shop)" "deploy"
    assert_eq "Database" "$(dk_owner server-manager-postgres "")" "db"
    assert_eq "Cloudflare" "$(dk_owner server-manager-cloudflared "")" "cf"
    assert_eq "blog" "$(dk_owner web blog)" "project"
}
test_owned_is_exact() {
    _mkapp shop
    assert_false lookalike dk_owned server-manager-postgres-old ""
    assert_false unknown_app dk_owned x sm-unknown
    assert_true app dk_owned x sm-shop
}
test_items_running_first() {
    _docker_reply() { case "$1" in
        ps) printf 'b|exited||\na|running|0.0.0.0:8080->80/tcp, [::]:8080->80/tcp|\n';;
        stats) printf 'a|1.50%%|12MiB / 1.9GiB\n';; esac; return 0; }
    local out; out=$(dk_container_items)
    assert_eq a "$(head -n1 <<<"$out" | cut -f1)" "running first"
    assert_contains "$(head -n1 <<<"$out")" "12MiB" "ram"; assert_contains "$(head -n1 <<<"$out")" "8080" "port"
    assert_contains "$(sed -n 2p <<<"$out")" "exited · - -" "stopped has no cpu/ram"
}
test_no_containers_says_so() {
    _docker_reply() { return 0; }
    ANSWERS="" dk_containers
    assert_contains "$(cat "$T/ui.log")" "No containers yet." "said"
    assert_not_contains "$(cat "$T/ui.log")" "MENU Containers" "no empty picker"
}
test_stop_owned_asks_with_effect() {
    _mkapp shop; _ct running sm-shop
    ANSWERS=$'stop\nno' dk_container_menu sm-shop-web-1
    assert_contains "$(cat "$T/ui.log")" "shop's website goes down" "effect"
    assert_contains "$(cat "$T/ui.log")" "(Deploy > Apps)" "where"
    assert_not_contains "$(cat "$T/docker.log")" "docker stop" "not stopped"
}
test_stop_other_no_question() {
    _ct running blog
    ANSWERS=$'stop' dk_container_menu web
    assert_contains "$(cat "$T/docker.log")" "docker stop web" "stopped"
    assert_not_contains "$(cat "$T/ui.log")" "YESNO" "no question"
}
test_logs_of_app_are_masked() {
    _mkapp shop; echo 'K=secretvalue' >"$DP_APPS_DIR/shop/.env"; _ct running sm-shop
    ANSWERS=$'logs' dk_container_menu sm-shop-web-1
    assert_contains "$(cat "$T/ui.log")" "key=***" "masked"; assert_not_contains "$(cat "$T/ui.log")" "secretvalue" "hidden"
}
test_action_reports_docker_error() {
    _ct running blog
    ANSWERS=$'restart' dk_container_menu web
    assert_contains "$(cat "$T/ui.log")" "Cannot connect to the Docker daemon" "reason shown"
}

# --- Task 4: disk usage and cleanup --------------------------------------------------------
_df_reply() {
    _docker_reply() { case "$*" in
        "system df --format {{.Type}}|{{.TotalCount}}|{{.Active}}|{{.Size}}|{{.Reclaimable}}") cat <<'J'
Images|5|2|1.2GB|800MB (66%)
Containers|3|1|12.5kB|0B (0%)
Local Volumes|2|1|512MB|100MB (19%)
Build Cache|40|0|3.1GB|3.1GB
J
        ;; esac; return 0; }
}
test_to_bytes() {
    assert_eq 1200000000 "$(dk_to_bytes 1.2GB)" "GB"
    assert_eq 512000000 "$(dk_to_bytes 512MB)" "MB"
    assert_eq 12500 "$(dk_to_bytes 12.5kB)" "kB"
    assert_eq 0 "$(dk_to_bytes 0B)" "B"
    assert_eq 3100000000 "$(dk_to_bytes '3.1GB (45%)')" "percent ignored"
}
test_used_bytes_sums_df() {
    _df_reply; assert_eq 4812012500 "$(dk_used_bytes)" "sum"
}
test_df_text_lines() {
    _df_reply; local t; t=$(dk_df_text)
    assert_contains "$t" "Images" "images"; assert_contains "$t" "Build cache" "cache"
    assert_contains "$t" "Volumes" "volumes"; assert_contains "$t" "never deletes them" "promise"
}
test_cleanup_spares_our_containers() {
    _mkapp shop
    _docker_reply() { [[ $1 == ps ]] && printf 'server-manager-postgres|\nsm-shop-web-1|sm-shop\nold-thing|\n'; return 0; }
    assert_eq old-thing "$(dk_removable_stopped)" "only the foreign one"
}
test_cleanup_never_touches_volumes() {
    _docker_reply() { [[ $1 == ps ]] && printf 'old-thing|\n'; return 0; }
    dk_clean_safe >/dev/null
    ANSWERS="stopped dangling cache allimages" dk_cleanup_menu >/dev/null
    assert_contains "$(cat "$T/docker.log")" "docker rm old-thing" "removed stopped"
    assert_contains "$(cat "$T/docker.log")" "image prune -a -f" "all images when ticked"
    assert_not_contains "$(cat "$T/docker.log")" "volume rm" "no volume delete"
    assert_not_contains "$(cat "$T/docker.log")" "volume prune" "no volume prune"
    assert_not_contains "$(cat "$T/docker.log")" "system prune" "no system prune"
}
test_all_unused_images_off_by_default() {
    ANSWERS="" dk_cleanup_menu
    local a; a=$(cat "$T/check.args")
    assert_eq OFF "$(grep -A2 -x allimages <<<"$a" | sed -n 3p)" "allimages off"
    local k; for k in stopped dangling cache; do assert_eq ON "$(grep -A2 -x "$k" <<<"$a" | sed -n 3p)" "$k on"; done
}
test_disk_manager_uses_safe_cleanup() {
    _docker_reply() { return 0; }
    ANSWERS="docker" cleanup_menu </dev/null >/dev/null 2>&1
    assert_contains "$(cat "$T/docker.log")" "image prune -f" "safe set"
    assert_not_contains "$(cat "$T/docker.log")" "system prune" "not system prune"
}

# --- Task 5: open ports ---------------------------------------------------------------------
_ports_reply() {
    _docker_reply() { [[ $1 == ps ]] && printf '%s\n' \
        'web|0.0.0.0:8080->80/tcp, [::]:8080->80/tcp, 127.0.0.1:9000->9000/tcp' \
        'db|5432/tcp' 'r|0.0.0.0:8000-8001->8000-8001/tcp' 'v6local|[::1]:7000->7000/tcp'; return 0; }
}
test_open_ports_parsing() {
    _ports_reply; local o; o=$(dk_open_ports)
    assert_eq 3 "$(grep -c . <<<"$o")" "three outside ports"
    assert_contains "$o" $'web\t0.0.0.0:8080 -> 80/tcp' "v4"
    assert_contains "$o" $'web\t[::]:8080 -> 80/tcp' "v6"
    assert_contains "$o" $'r\t0.0.0.0:8000-8001 -> 8000-8001/tcp' "range"
}
test_ports_text_explains_fix() {
    _ports_reply; local t; t=$(dk_ports_text)
    assert_contains "$t" "ufw does not block them" "why"; assert_contains "$t" '127.0.0.1:8080:80' "fix"
}
test_no_open_ports_good() {
    _docker_reply() { [[ $1 == ps ]] && echo 'db|5432/tcp'; return 0; }
    assert_contains "$(dk_ports_text)" "No container is reachable from outside. Good." "none"
}

# --- Task 6: help ---------------------------------------------------------------------------
test_help_lines_fit() {
    dk_help
    local t; t=$(sed -n '/^TEXT/,$p' "$T/ui.log" | sed 1d)
    assert_contains "$t" "never deletes" "volume promise"
    assert_eq "" "$(awk 'length > 64' <<<"$t")" "lines over 64"
}

# --- final review fixes -------------------------------------------------------------------
_daemon_gone() { _docker_reply() { echo "Cannot connect to the Docker daemon at unix:///var/run/docker.sock" >&2; return 1; }; }
test_ports_daemon_down_is_not_good() {
    _daemon_gone; local t; t=$(dk_ports_text)
    assert_contains "$t" "Cannot connect to the Docker daemon" "error shown"; assert_not_contains "$t" "Good." "no false all-clear"
}
test_containers_daemon_down_is_not_empty() {
    _daemon_gone; ANSWERS="" dk_containers
    assert_contains "$(cat "$T/ui.log")" "Cannot connect to the Docker daemon" "error shown"
    assert_not_contains "$(cat "$T/ui.log")" "No containers yet." "not empty"
}
test_disk_daemon_down_shows_error() {
    _daemon_gone; assert_contains "$(dk_df_text)" "Cannot connect to the Docker daemon" "error shown"
}
test_stats_match_exact_name() {
    _docker_reply() { case "$1" in
        ps) printf 'web|running||\nshop-web|running||\n';;
        stats) printf 'shop-web|9.00%%|99MiB / 1GiB\nweb|1.00%%|11MiB / 1GiB\n';; esac; return 0; }
    assert_contains "$(grep $'^web\t' <<<"$(dk_container_items)")" "11MiB" "own numbers"
}
test_disk_usage_without_jq() {
    _df_reply; jq() { return 127; }
    assert_eq 4812012500 "$(dk_used_bytes)" "sum"; assert_contains "$(dk_df_text)" "Build cache" "table"
}

# --- deferred minors ------------------------------------------------------------------------
test_install_stopped_says_not_running() {
    _docker_reply() { [[ $1 == info ]] && return 1; return 0; }; _systemctl_reply() { return 1; }
    docker_install "Docker" "Docker > Install"; assert_eq 1 $? "fails"
    assert_contains "$(cat "$T/ui.log")" "installed but did not start" "right reason"
    assert_not_contains "$(cat "$T/ui.log")" "could not be installed" "not an install failure"
}
test_compose_installed_but_daemon_down_says_so() {
    _docker_reply() { case "$1" in compose) [[ -f $T/cplug ]];; info) return 1;; esac; }
    _apt-get_reply() { touch "$T/cplug"; }      # runs in a pipe: a file, not a variable
    ANSWERS=yes docker_install_compose "Add app" "Deploy > Apps > Add app"; assert_eq 1 $? "not ready"
    assert_contains "$(cat "$T/ui.log")" "installed but did not start" "said"
}
test_checklist_shows_what_each_frees() {
    _df_reply_v
    ANSWERS="" dk_cleanup_menu
    local a; a=$(cat "$T/check.args")
    assert_contains "$a" "Old builds - <none> images, about 300 MB" "dangling size"
    assert_contains "$a" "Build cache - 3.1 GB, next build is slower" "cache size"
    assert_contains "$a" "All unused images - 800 MB, pulled again when needed" "images size"
    assert_contains "$a" "Stopped containers - 2 (never this tool's own)" "count"
}
test_unused_volumes_show_size() {
    _df_reply_v
    assert_contains "$(dk_df_text)" "oldvol  1.5GB" "size listed"
    assert_not_contains "$(dk_df_text)" "usedvol" "used volume not listed"
}
test_header_size_is_cached() {
    _df_reply; dk_header ready >/dev/null; dk_header ready >/dev/null
    assert_eq 1 "$(grep -c 'system df' "$T/docker.log")" "one df for two redraws"
}
test_stats_cached_between_picker_redraws() {
    _docker_reply() { case "$1" in ps) echo 'a|running||';; stats) echo 'a|1%|1MiB / 1GiB';; esac; return 0; }
    dk_container_items >/dev/null; dk_container_items >/dev/null
    assert_eq 1 "$(grep -c 'docker stats' "$T/docker.log")" "one stats call"
}
test_dead_containers_removable() {
    dk_removable_stopped >/dev/null
    assert_contains "$(cat "$T/docker.log")" "status=dead" "dead included"
}
test_paused_counted_apart() {
    _docker_reply() { [[ $1 == ps ]] && printf 'running\npaused\nexited\n'; return 0; }
    assert_contains "$(dk_header ready)" "1 running · 1 paused · 1 stopped" "paused shown"
}
_df_reply_v() {
    _docker_reply() { case "$*" in
        "system df --format "*) printf '%s\n' 'Images|5|2|1.2GB|800MB (66%)' 'Containers|3|1|12.5kB|0B (0%)' \
            'Local Volumes|2|1|2GB|1.5GB (75%)' 'Build Cache|40|0|3.1GB|3.1GB';;
        "system df -v --format "*) printf '%s\n' 'oldvol|0|1.5GB' 'usedvol|1|500MB';;
        "images -f dangling=true"*) printf '%s\n' '200MB' '100MB';;
        ps*) printf '%s\n' 'old-a|' 'old-b|';; esac; return 0; }
}

# --- log limits: Task 1 ----------------------------------------------------------------------
test_log_state_unlimited_without_file() { assert_eq unlimited "$(dk_log_state)" "none"; }
test_log_state_reads_limit() {
    echo '{"log-driver":"json-file","log-opts":{"max-size":"10m","max-file":"3"}}' >"$DK_DAEMON_JSON"
    assert_eq "10m x 3" "$(dk_log_state)" "limit"
}
test_set_keeps_other_keys() {
    echo '{"data-root":"/data/docker","log-opts":{"labels":"x"}}' >"$DK_DAEMON_JSON"
    assert_true ok dk_log_set 20m 5
    local j=$DK_DAEMON_JSON
    assert_eq /data/docker "$(jq -r '.["data-root"]' "$j")" "other key"
    assert_eq x "$(jq -r '.["log-opts"].labels' "$j")" "other log-opt"
    assert_eq 20m "$(jq -r '.["log-opts"]["max-size"]' "$j")" "size"
    assert_eq '"5"' "$(jq -c '.["log-opts"]["max-file"]' "$j")" "files as string"
    assert_eq json-file "$(jq -r '.["log-driver"]' "$j")" "driver"
    assert_contains "$(cat "$j.bak")" "data-root" "backup"
    assert_contains "$(cat "$T/systemctl.log")" "restart docker" "restarted"
}
test_set_empty_file_is_ok() {
    : >"$DK_DAEMON_JSON"
    assert_true ok dk_log_set 10m 3; assert_eq 10m "$(jq -r '.["log-opts"]["max-size"]' "$DK_DAEMON_JSON")" "written"
}
test_set_refuses_invalid_json() {
    echo '{bad' >"$DK_DAEMON_JSON"
    assert_false refused dk_log_set 10m 3
    assert_eq '{bad' "$(cat "$DK_DAEMON_JSON")" "unchanged"; assert_contains "$DK_REASON" "not valid JSON" "reason"
    assert_false "no restart" grep -q restart "$T/systemctl.log"
}
test_set_rejects_bad_values() {
    assert_false size dk_log_set 10x 3; assert_false zero dk_log_set 10m 0; assert_false many dk_log_set 10m 21
    assert_false "nothing written" test -e "$DK_DAEMON_JSON"
}
test_set_restores_when_docker_fails() {
    echo '{"data-root":"/x"}' >"$DK_DAEMON_JSON"
    _docker_reply() { [[ $1 == info ]] && return 1; return 0; }
    assert_false fails dk_log_set 10m 3
    assert_eq '{"data-root":"/x"}' "$(cat "$DK_DAEMON_JSON")" "restored"
    assert_eq 2 "$(grep -c '^systemctl restart docker' "$T/systemctl.log")" "restarted twice"
    assert_contains "$DK_REASON" "journalctl -u docker -n 50" "where to look"
}
test_no_comeback_lists_policy_no() {
    _docker_reply() { case "$1" in ps) printf 'id1\nid2\n';; inspect) printf '/a|no\n/b|unless-stopped\n';; esac; return 0; }
    assert_eq a "$(dk_no_comeback)" "only policy no"
}

# --- log limits: Task 2 ----------------------------------------------------------------------
test_unlimited_lists_no_max_size() {
    _docker_reply() { case "$1" in ps) printf 'id1\nid2\n';; inspect) printf '/a|json-file|map[]\n/b|json-file|map[max-file:3 max-size:10m]\n';; esac; return 0; }
    assert_eq a "$(dk_unlimited)" "only a"
}
test_recreate_nothing_says_so() {
    assert_contains "$(dk_recreate_ours)" "Nothing to recreate" "said"
}
test_recreate_app_uses_current_release() {
    _mkapp shop; mkdir -p "$DP_SRV/shop/releases/20260101-000000-1111111"
    ln -sfn "$DP_SRV/shop/releases/20260101-000000-1111111" "$DP_SRV/shop/current"
    dk_recreate_ours >/dev/null
    assert_contains "$(cat "$T/docker.log")" "-p sm-shop" "project"
    assert_contains "$(cat "$T/docker.log")" "up -d --force-recreate" "recreated"
}
test_menu_set_flow() {
    dk_no_comeback() { echo a; }
    ANSWERS=$'set\n20m\n5\nyes' dk_logs_menu
    assert_contains "$(cat "$T/ui.log")" "do NOT start again by themselves: a" "warned"
    assert_contains "$(cat "$T/ui.log")" "only to containers created from now on" "after text"
    assert_eq 20m "$(jq -r '.["log-opts"]["max-size"]' "$DK_DAEMON_JSON")" "set"
}
test_menu_item_shows_state() {
    ANSWERS="" dk_menu
    assert_contains "$(cat "$T/menu.args")" "Log limits - cap each container's log (now: unlimited)" "item"
}

# --- log limits: Task 3 ----------------------------------------------------------------------
_logfile_reply() {
    printf 'hello' >"$T/a.log"; LOGF=$T/a.log
    _docker_reply() { case "$1" in ps) printf 'id1\nid2\n';; inspect) printf '/a|%s\n/b|\n' "$LOGF";; esac; return 0; }
}
test_log_files_skip_missing() {
    _logfile_reply; local o; o=$(dk_log_files)
    assert_eq 1 "$(grep -c . <<<"$o")" "one file"; assert_eq "a|$LOGF|5" "$o" "line"
}
test_df_text_shows_container_logs() {
    _df_reply; assert_contains "$(dk_df_text)" "Container logs" "line"
}
test_big_logs_threshold() {
    _logfile_reply
    DK_BIGLOG_MB=0; assert_contains "$(dk_big_logs)" "a|" "over 0"
    DK_BIGLOG_MB=100; assert_eq "" "$(dk_big_logs)" "not over 100"
}
test_shrink_big_logs_empties_file() {
    _logfile_reply; DK_BIGLOG_MB=0
    ANSWERS="biglogs" dk_cleanup_menu >/dev/null 2>&1
    assert_true exists test -f "$LOGF"; assert_eq 0 "$(stat -c %s "$LOGF")" "emptied"
}
test_biglogs_off_by_default() {
    _logfile_reply; ANSWERS="" dk_cleanup_menu
    local a; a=$(cat "$T/check.args")
    assert_eq OFF "$(grep -A2 -x biglogs <<<"$a" | sed -n 3p)" "off"
    assert_contains "$(grep -A1 -x biglogs <<<"$a" | sed -n 2p)" "log history is lost" "warned"
}
test_help_mentions_log_limits() {
    dk_help; assert_contains "$(cat "$T/ui.log")" "Log limits" "help"
}

# --- log limits: review fixes ----------------------------------------------------------------
test_rollback_resets_systemd_limit_first() {
    echo '{"data-root":"/x"}' >"$DK_DAEMON_JSON"
    _docker_reply() { [[ $1 == info ]] && return 1; return 0; }
    dk_log_set 10m 3
    local l; l=$(cat "$T/systemctl.log")
    assert_contains "$l" "reset-failed docker.service docker.socket" "start limit cleared"
    assert_eq "restart docker" "$(grep -A1 'reset-failed' <<<"$l" | sed -n 2p | sed 's/^systemctl //')" "then restart"
}
test_rollback_says_when_docker_stays_down() {
    echo '{}' >"$DK_DAEMON_JSON"
    _docker_reply() { [[ $1 == info ]] && return 1; return 0; }
    dk_log_set 10m 3; assert_contains "$DK_REASON" "Docker is STILL DOWN" "said"
}
test_rollback_ok_when_docker_returns() {
    echo '{}' >"$DK_DAEMON_JSON"
    _docker_reply() { [[ $1 == info ]] && (( $(grep -c 'restart docker' "$T/systemctl.log") < 2 )) && return 1; return 0; }
    dk_log_set 10m 3
    assert_not_contains "$DK_REASON" "STILL DOWN" "running again"; assert_contains "$DK_REASON" "put back" "rolled back"
}
test_write_failure_stops_before_restart() {
    echo '{}' >"$DK_DAEMON_JSON"
    mv() { return 1; }
    assert_false fails dk_log_set 10m 3
    assert_contains "$DK_REASON" "could not write" "reason"
    assert_false "no restart" grep -q restart "$T/systemctl.log"
    assert_eq "" "$(ls "$T" | grep 'daemon\.json\.' | grep -v '\.bak$')" "no temp file left"
}
test_backup_failure_stops() {
    echo '{}' >"$DK_DAEMON_JSON"
    cp() { return 1; }
    assert_false fails dk_log_set 10m 3; assert_contains "$DK_REASON" "backup" "reason"
}
test_restart_failure_puts_file_back() {
    echo '{"a":1}' >"$DK_DAEMON_JSON"
    _systemctl_reply() { [[ $1 == restart ]] && return 1; return 0; }
    assert_false fails dk_log_set 10m 3
    assert_eq '{"a":1}' "$(cat "$DK_DAEMON_JSON")" "put back"; assert_contains "$DK_REASON" "could not restart Docker" "reason"
}
test_no_docker_unit_refuses() {
    _systemctl_reply() { [[ $1 == cat ]] && return 1; return 0; }
    assert_false refused dk_log_set 10m 3
    assert_false "nothing written" test -e "$DK_DAEMON_JSON"; assert_contains "$DK_REASON" "docker.service" "reason"
}
test_state_names_other_driver() {
    echo '{"log-driver":"local"}' >"$DK_DAEMON_JSON"
    assert_eq "local driver (has its own limit)" "$(dk_log_state)" "local"
    echo '{"log-driver":"journald"}' >"$DK_DAEMON_JSON"
    assert_eq "journald driver" "$(dk_log_state)" "journald"
}
test_switching_driver_drops_its_options() {
    echo '{"log-driver":"syslog","log-opts":{"syslog-address":"udp://1.2.3.4:514"}}' >"$DK_DAEMON_JSON"
    dk_log_set 10m 3
    assert_eq null "$(jq -r '.["log-opts"]["syslog-address"]' "$DK_DAEMON_JSON")" "dropped"
    assert_eq json-file "$(jq -r '.["log-driver"]' "$DK_DAEMON_JSON")" "driver"
}
test_set_confirm_names_driver_change() {
    echo '{"log-driver":"journald"}' >"$DK_DAEMON_JSON"; dk_no_comeback() { :; }
    ANSWERS=$'set\n10m\n3\nno' dk_logs_menu
    assert_contains "$(cat "$T/ui.log")" "changes the log driver from journald to json-file" "warned"
}
test_unlimited_ignores_other_drivers() {
    _docker_reply() { case "$1" in ps) printf 'id1\nid2\nid3\n';; inspect) printf '/a|json-file|map[]\n/b|local|map[]\n/c|json-file|map[max-size:10m]\n';; esac; return 0; }
    assert_eq a "$(dk_unlimited)" "only json-file without max-size"
}

# --- round 3: containers stopped on purpose -------------------------------------------
test_stop_marks_and_start_clears() {
    _dk_do stop web; assert_true "marked" docker_stopped_on_purpose web
    _dk_do start web; assert_false "cleared" docker_stopped_on_purpose web
    _dk_do stop web; _dk_do restart web; assert_false "restart clears" docker_stopped_on_purpose web
}
test_failed_stop_does_not_mark() {
    _docker_reply() { [[ $1 == stop ]] && return 1; return 0; }
    _dk_do stop web; assert_false "not marked" docker_stopped_on_purpose web
}
test_db_stop_marks_db_start_clears() {
    mkdir -p "$DB_DIR"; touch "$DB_COMPOSE"
    db_stop; assert_true "db marked" docker_stopped_on_purpose "$DB_CT"
    db_wait_healthy() { return 0; }
    db_start; assert_false "db cleared" docker_stopped_on_purpose "$DB_CT"
    db_stop; db_restart; assert_false "db restart clears" docker_stopped_on_purpose "$DB_CT"
}
test_deploy_up_clears_app_containers() {
    APP_NAME=shop APP_COMPOSE=compose.yml
    docker_mark_stopped sm-shop-web-1
    _docker_reply() { [[ $* == *" ps -a --format"* ]] && echo sm-shop-web-1; return 0; }
    local out; out=$(dp_up "$T/rel"); assert_eq 0 $? "up ok"
    assert_false "cleared after deploy" docker_stopped_on_purpose sm-shop-web-1
    assert_eq "" "$out" "no names printed"
}
test_deploy_up_keeps_up_failure() {
    APP_NAME=shop APP_COMPOSE=compose.yml
    _docker_reply() { [[ $* == *" up -d"* ]] && return 1; return 0; }
    dp_up "$T/rel"; assert_eq 1 $? "failure kept"
}
test_marker_refuses_bad_names() {
    docker_mark_stopped "../x"; docker_mark_stopped ""
    assert_eq "" "$(ls -A "$STATE_DIR/stopped-on-purpose" 2>/dev/null)" "nothing written"
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
