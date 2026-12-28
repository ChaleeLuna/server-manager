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

# --- Task 3: container alerts -------------------------------------------------------------
# _ct <inspect line...>  - docker answers ps / inspect with these containers
_ct() {
    printf '%s\n' "$@" >"$T/inspect"
    _docker_reply() {
        case "$1 ${2:-}" in
            "info "*)       [[ -z ${DOCKER_DOWN:-} ]] ;;
            "ps -a")        [[ -s $T/inspect ]] && awk '{print "id" NR}' "$T/inspect"; return 0 ;;
            "ps -q")        grep -c '|running|' "$T/inspect" | xargs seq 2>/dev/null | sed 's/^/id/'; return 0 ;;
            "inspect "*)    (( ${INSPECT_RC:-0} )) && return "$INSPECT_RC"; cat "$T/inspect" ;;
            *)              return 0 ;;
        esac
    }
}
_pass() { alerts_load; AL_SEEN=(); AL_REPORT=(); al_containers_check; _al_resolve; }
_tg() { sed "s/&gt;/>/g; s/&lt;/</g; s/&amp;/\&/g" "$T/tg.log"; }   # text as the owner reads it

test_ct_down_crash_alerts() {
    _ct "/web|exited|false|1|false||0|unless-stopped"; _pass
    assert_contains "$(_tg)" "Container web is down (exit 1). See: Docker > Containers." "down"
}
test_ct_down_oom_says_out_of_memory() {
    _ct "/web|exited|false|137|true||0|always"; _pass
    assert_contains "$(_tg)" "Container web is down (exit 137, out of memory)." "oom"
}
test_ct_clean_stop_from_shell_is_quiet() {
    _ct "/web|exited|false|143|false||0|unless-stopped" "/api|exited|false|0|false||0|always"; _pass
    assert_eq "" "$(_tg)" "quiet"
}
test_ct_stopped_on_purpose_is_quiet() {
    _ct "/web|exited|false|1|false||0|unless-stopped"; docker_mark_stopped web; _pass
    assert_eq "" "$(_tg)" "quiet"
}
test_ct_policy_no_is_never_down() {
    _ct "/job|exited|false|1|false||0|no"; _pass
    assert_eq "" "$(_tg)" "quiet"
}
test_ct_unhealthy() {
    _ct "/web|running|false|0|false|unhealthy|0|always"; _pass
    assert_contains "$(_tg)" "Container web is unhealthy (its healthcheck fails). See: Docker > Containers." "unhealthy"
}
test_ct_restart_loop_by_count() {
    _ct "/web|running|false|0|false||2|always"; _pass
    assert_eq "" "$(_tg)" "first pass quiet"
    _ct "/web|running|false|0|false||5|always"; _pass
    assert_contains "$(_tg)" "Container web keeps restarting (3 restarts in 10 min). See: Docker > Containers." "loop"
}
test_ct_restarting_two_passes() {
    _ct "/web|restarting|true|1|false||1|always"; _pass
    assert_not_contains "$(_tg)" "keeps restarting" "first pass quiet"
    _pass
    assert_contains "$(_tg)" "Container web keeps restarting" "second pass"
}
test_ct_recreated_container_resets_count() {
    _ct "/web|running|false|0|false||9|always"; _pass
    _ct "/web|running|false|0|false||0|always"; _pass
    _ct "/web|running|false|0|false||2|always"; _pass
    assert_eq "" "$(_tg)" "no loop"
}
test_ct_removed_container_resolves() {
    _ct "/web|exited|false|1|false||0|always"; _pass
    _ct; _pass
    assert_contains "$(_tg)" "RESOLVED" "resolved"
}
test_ct_own_db_missing() {
    mkdir -p "$DB_DIR"; touch "$DB_COMPOSE"
    _ct; _pass
    assert_contains "$(_tg)" "Container server-manager-postgres is missing. Start it: Database > Start." "missing"
}
test_ct_own_cloudflared_missing() {
    dp_cf_ready() { return 0; }
    _ct; _pass
    assert_contains "$(_tg)" "Container server-manager-cloudflared is missing. Start it: Deploy > Cloudflare." "missing"
}
test_ct_docker_down_keeps_open_alerts() {
    mkdir -p "$DB_DIR"; touch "$DB_COMPOSE"
    _ct "/web|exited|false|1|false||0|always" "/server-manager-postgres|running|false|0|false|healthy|0|unless-stopped"; _pass
    : >"$T/tg.log"
    DOCKER_DOWN=1 _pass
    assert_not_contains "$(_tg)" "RESOLVED" "nothing resolved"
    assert_not_contains "$(_tg)" "Container web" "not sent again"
    assert_contains "$(_tg)" "Docker is not running - containers are not checked. See: Docker > Start Docker." "docker down"
    assert_true "still open" test -f "$AL_STATE/active/ct-down-web"
}
test_ct_docker_down_alert_only_when_needed() {
    _ct; DOCKER_DOWN=1 _pass
    assert_eq "" "$(_tg)" "nothing needs Docker"
    mkdir -p "$DB_DIR"; touch "$DB_COMPOSE"
    DOCKER_DOWN=1 _pass
    assert_contains "$(_tg)" "Docker is not running" "Database needs it"
}
test_ct_docker_down_resolves_when_back() {
    mkdir -p "$DB_DIR"; touch "$DB_COMPOSE"
    _ct "/server-manager-postgres|running|false|0|false|healthy|0|unless-stopped"; DOCKER_DOWN=1 _pass
    _pass
    assert_contains "$(_tg)" "RESOLVED" "back"
}
test_ct_inspect_failure_keeps_open_alerts() {
    _ct "/web|exited|false|1|false||0|always"; _pass
    : >"$T/tg.log"
    INSPECT_RC=1 _pass
    assert_not_contains "$(_tg)" "RESOLVED" "kept"
}
test_ct_names_and_no_health() {
    _ct "/my.app_1-x|running|false|0|false||0|always" "/b.c|exited|false|2|false||0|on-failure"; _pass
    assert_contains "$(_tg)" "Container b.c is down (exit 2)" "bare name"
    assert_eq 1 "$(_tg | grep -c Container)" "only one"
    assert_eq "ct-down-b.c" "$(ls "$AL_STATE/active")" "safe key"
}
test_ct_off_when_a_docker_0() {
    _only A_DISK; disk_usage_list() { :; }
    _ct "/web|exited|false|1|false||0|always"
    alerts_run >/dev/null
    assert_not_contains "$(cat "$T/docker.log")" "inspect" "not asked"
}
test_ct_runs_from_alerts_run() {
    _only A_DOCKER
    _ct "/web|exited|false|1|false||0|always"
    alerts_run >/dev/null
    assert_contains "$(_tg)" "Container web is down" "wired"
}
test_ct_problem_count() {
    _ct "/web|exited|false|1|false||0|always" "/api|running|false|0|false|unhealthy|0|always"; _pass
    assert_eq 2 "$(al_ct_problem_count)" "two"
}

test_ram_problem_resolves() {
    _only A_RAM; RAM_FREE_PCT=99; alerts_save
    alerts_run >/dev/null
    RAM_FREE_PCT=1; alerts_save
    alerts_run >/dev/null
    assert_contains "$(_tg)" "RESOLVED" "a plain key like ram resolves"
}

# --- Task 4: disk-full forecast -----------------------------------------------------------
G=1073741824
# _hist <mount> <size> <used...>  - one sample a day, oldest first, the last one today
_hist() {
    local m=$1 size=$2; shift 2
    local n=$# i=0 u
    for u in "$@"; do
        echo "$(date -d "-$(( n - 1 - i )) days" +%F) $m $u $size" >>"$STATE_DIR/disk-history"
        i=$(( i + 1 ))
    done
    # today's df answers like the newest sample, so sampling adds nothing new
    eval "_al_disk_bytes() { echo '$m $u $size'; }"
}

test_forecast_needs_3_days() {
    _hist / $(( 100 * G )) $(( 80 * G )) $(( 90 * G ))
    assert_eq "forecast after 3 days of data" "$(al_forecast_text /)" "too few"
}
test_forecast_not_growing() {
    _hist / $(( 100 * G )) $(( 80 * G )) $(( 80 * G )) $(( 80 * G )) $(( 80 * G )) $(( 80 * G ))
    assert_eq "not growing" "$(al_forecast_text /)" "flat"
}
test_forecast_grows() {
    _hist / $(( 100 * G )) $(( 80 * G )) $(( 81 * G )) $(( 82 * G )) $(( 83 * G )) $(( 84 * G ))
    assert_eq "full in ~16 days" "$(al_forecast_text /)" "16 days"
}
test_forecast_alert_under_limit() {
    _only A_FORECAST; FORECAST_DAYS=20; alerts_save
    _hist / $(( 100 * G )) $(( 80 * G )) $(( 81 * G )) $(( 82 * G )) $(( 83 * G )) $(( 84 * G ))
    alerts_run >/dev/null
    assert_contains "$(_tg)" "Disk / will be full in about 16 days (grows 1.0G/day). Free space: Disk Manager." "alert"
}
test_forecast_no_alert_over_limit() {
    _only A_FORECAST
    _hist / $(( 100 * G )) $(( 80 * G )) $(( 81 * G )) $(( 82 * G )) $(( 83 * G )) $(( 84 * G ))
    alerts_run >/dev/null
    assert_eq "" "$(_tg)" "16 days is over 14"
}
test_forecast_resolves() {
    _only A_FORECAST; FORECAST_DAYS=20; alerts_save
    _hist / $(( 100 * G )) $(( 80 * G )) $(( 81 * G )) $(( 82 * G )) $(( 83 * G )) $(( 84 * G ))
    alerts_run >/dev/null
    : >"$STATE_DIR/disk-history"
    _hist / $(( 100 * G )) $(( 84 * G )) $(( 84 * G )) $(( 84 * G )) $(( 84 * G ))
    alerts_run >/dev/null
    assert_contains "$(_tg)" "RESOLVED" "resolved"
}
test_forecast_key_does_not_trip_disk_pct() {
    _only A_FORECAST; FORECAST_DAYS=20; alerts_save
    disk_usage_list() { echo "84 /"; }
    _hist / $(( 100 * G )) $(( 80 * G )) $(( 81 * G )) $(( 82 * G )) $(( 83 * G )) $(( 84 * G ))
    alerts_run >/dev/null; alerts_run >/dev/null
    assert_not_contains "$(_tg)" "RESOLVED" "kept while A_DISK is off"
}
test_forecast_sample_once_a_day() {
    _al_disk_bytes() { echo "/ 5 10"; echo "/data 1 10"; }
    al_disk_sample; al_disk_sample
    assert_eq 2 "$(grep -c "^$(date +%F) " "$STATE_DIR/disk-history")" "one line per mount"
}
test_forecast_keeps_30_days() {
    echo "$(date -d '-40 days' +%F) / 1 10" >"$STATE_DIR/disk-history"
    echo "$(date -d '-29 days' +%F) / 1 10" >>"$STATE_DIR/disk-history"
    _al_disk_bytes() { echo "/ 5 10"; }
    al_disk_sample
    assert_not_contains "$(cat "$STATE_DIR/disk-history")" "$(date -d '-40 days' +%F)" "old line gone"
    assert_contains "$(cat "$STATE_DIR/disk-history")" "$(date -d '-29 days' +%F)" "29 days kept"
}
test_forecast_resized_disk_uses_new_size() {
    local i
    for i in 4 3 2 1; do echo "$(date -d "-$i days" +%F) / $(( (84 - i) * G )) $(( 100 * G ))" >>"$STATE_DIR/disk-history"; done
    echo "$(date +%F) / $(( 84 * G )) $(( 200 * G ))" >>"$STATE_DIR/disk-history"
    assert_eq "grow 116 $G" "$(al_forecast /)" "days from the new size"
}
test_forecast_ignores_other_mounts() {
    _hist /data $(( 100 * G )) $(( 80 * G )) $(( 81 * G )) $(( 82 * G ))
    assert_eq "forecast after 3 days of data" "$(al_forecast_text /)" "no data for /"
}
test_disk_overview_shows_forecast() {
    _hist / $(( 100 * G )) $(( 80 * G )) $(( 81 * G )) $(( 82 * G )) $(( 83 * G )) $(( 84 * G ))
    disks_overview
    assert_contains "$(cat "$T/ui.log")" "FORECAST (at the current rate)" "section"
    assert_contains "$(cat "$T/ui.log")" "full in ~16 days" "line"
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
