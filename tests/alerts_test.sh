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
            "inspect "*)    cat "$T/inspect"; return "${INSPECT_RC:-0}" ;;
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

# --- Task 6: weekly restore test ----------------------------------------------------------
# A fake PostgreSQL: databases live in $T/dbs (one name a line); answers from TABLES / ROWS.
_pg() {
    mkdir -p "$DB_DIR"; touch "$DB_COMPOSE"
    _rt_free_bytes() { echo "${FREE:-999999999999}"; }
    printf '%s\n' "$@" >"$T/dbs"
    printf '215; 1259 16390 TABLE public a postgres\n216; 1259 16391 TABLE public b postgres\n217; 1259 16392 TABLE public c postgres\n3000; 0 16390 TABLE DATA public a postgres\n' >"$T/list"
    _docker_reply() {
        local sql
        case "$*" in
            "info -f"*)                    echo "$T" ;;
            "inspect -f {{.State.Health.Status}}"*) echo healthy ;;
            *" pg_restore --list"*)        cat "$T/list" ;;
            *" pg_restore -U"*)            return "${PGR_RC:-0}" ;;
            *" psql "*)
                sql=$(cat "$T/last_stdin")
                case $sql in
                    "SELECT datname FROM pg_database WHERE NOT"*) cat "$T/dbs" ;;
                    "SELECT 1 FROM pg_database WHERE datname = "*)
                        local n=${sql#*datname = \'}; n=${n%%\'*}; grep -qx "$n" "$T/dbs" && echo 1 ;;
                    "CREATE DATABASE "*) local n=${sql#CREATE DATABASE }; echo "${n%;}" >>"$T/dbs" ;;
                    "DROP DATABASE "*)   local n=${sql#DROP DATABASE }; n=${n%% *}; sed -i "/^$n\$/d" "$T/dbs" ;;
                    *pg_tables*)         echo "${TABLES:-3}" ;;
                    ANALYZE*)            echo "${ROWS:-1}" ;;
                esac ;;
        esac
        return 0
    }
}
_dump() { truncate -s "${2:-1000}" "$DB_BACKUP_DIR/${1}_2026-12-27_030000.dump"; }
_rt_out() { cat "$STATE_DIR/restore-test-last" 2>/dev/null; }

test_rt_due_not_on_first_enable() {
    alerts_load
    assert_false "not due" rt_due
    assert_true "marker written" test -s "$AL_STATE/restore_test_at"
}
test_rt_due_after_set_time() {
    alerts_load; RESTORE_TEST="$(date -d yesterday +%a) 00:00"
    date -d '-8 days' +%s >"$AL_STATE/restore_test_at"
    assert_true "due" rt_due
}
test_rt_not_due_twice_a_week() {
    alerts_load; RESTORE_TEST="$(date -d yesterday +%a) 00:00"
    date +%s >"$AL_STATE/restore_test_at"
    assert_false "not again" rt_due
}
test_rt_not_due_before_the_time_today() {
    alerts_load; RESTORE_TEST="$(date +%a) 23:59"
    date -d '-2 days' +%s >"$AL_STATE/restore_test_at"
    [[ $(date +%H:%M) == 23:59 ]] && return 0
    assert_false "later today" rt_due
}
test_rt_off_never_due() {
    alerts_load; RESTORE_TEST=off; echo 0 >"$AL_STATE/restore_test_at"
    assert_false "off" rt_due
}
test_rt_ok_two_databases() {
    _pg shop blog; _dump shop; _dump blog
    rt_work >/dev/null
    assert_contains "$(_rt_out)" " OK 2 databases" "ok"
    assert_eq "" "$(_tg)" "no message when all is well"
    assert_eq "shop
blog" "$(cat "$T/dbs")" "test copies dropped"
}
test_rt_table_count_mismatch_fails() {
    TABLES=2; _pg shop; _dump shop
    rt_work >/dev/null
    assert_contains "$(_rt_out)" " FAILED shop - 2 of 3 tables" "recorded"
    assert_contains "$(_tg)" "Restore test FAILED: shop - 2 of 3 tables. The backups may not be usable." "told"
}
test_rt_empty_tables_fail() {
    ROWS=0; _pg shop; _dump shop
    rt_work >/dev/null
    assert_contains "$(_rt_out)" "FAILED shop - every table is empty" "empty"
}
test_rt_always_drops_test_db() {
    PGR_RC=1; _pg shop; _dump shop
    rt_work >/dev/null
    assert_contains "$(_rt_out)" "FAILED shop - pg_restore failed" "failed"
    assert_contains "$(cat "$T/stdin.log")" "DROP DATABASE smtest_shop" "dropped"
    assert_eq "" "$(cat "$STATE_DIR/restore-test-made" 2>/dev/null)" "nothing left to remember"
}
test_rt_too_big_skipped() {
    _pg shop; _dump shop 5368709121
    rt_work >/dev/null
    assert_contains "$(_rt_out)" "SKIPPED" "skipped"
    assert_contains "$(_rt_out)" "shop - too big to test weekly" "why"
    assert_not_contains "$(cat "$T/stdin.log" 2>/dev/null)" "CREATE DATABASE" "nothing made"
}
test_rt_low_disk_skipped() {
    _pg shop; _dump shop 1000
    FREE=$(( 2 * 1000 + 524288000 - 1 )) rt_work >/dev/null
    assert_contains "$(_rt_out)" "shop - not enough free disk" "skipped"
}
test_rt_skips_are_listed_with_ok() {
    _pg shop blog; _dump shop; _dump blog 5368709121
    rt_work >/dev/null
    assert_contains "$(_rt_out)" " OK 1 database; skipped: blog - too big to test weekly" "both"
}
test_rt_never_drops_foreign_smtest() {
    _pg shop smtest_shop; _dump shop
    rt_work >/dev/null
    assert_not_contains "$(cat "$T/stdin.log" 2>/dev/null)" "DROP DATABASE" "not dropped"
    assert_contains "$(_rt_out)" "shop - a database named smtest_shop already exists" "said"
    assert_contains "$(cat "$T/dbs")" "smtest_shop" "still there"
}
test_rt_drops_own_leftover_first() {
    _pg shop smtest_shop; _dump shop; echo smtest_shop >"$STATE_DIR/restore-test-made"
    rt_work >/dev/null
    local log; log=$(grep -E "^(CREATE|DROP) DATABASE" "$T/stdin.log")
    assert_eq "DROP DATABASE smtest_shop WITH (FORCE);
CREATE DATABASE smtest_shop;
DROP DATABASE smtest_shop WITH (FORCE);" "$log" "leftover dropped first"
    assert_contains "$(_rt_out)" " OK 1 database" "ok"
}
test_rt_refuses_non_smtest_name() {
    _pg shop; echo shop >"$STATE_DIR/restore-test-made"
    assert_false "refused" _rt_drop shop
    assert_not_contains "$(cat "$T/stdin.log" 2>/dev/null)" "DROP" "nothing sent"
}
test_rt_long_db_name() {
    local d; d=$(printf 'a%.0s' {1..63})
    local n; n=$(_rt_test_name "$d")
    assert_eq 63 "${#n}" "63 chars"; assert_true "valid" db_valid_name "$n"
}
_sb_fake() { # <parts in manifest> <folders made>
    SB_PARTS=$1 SB_MADE=$2
    sb_key_have() { return 0; }
    sb_local_list() { echo web-2026-12-27_0330.tar.gz.gpg; }
    mkdir -p "${SB_KEY%/*}"; echo key >"$SB_KEY"
    sb_open() { echo "PARTS=$SB_PARTS" >"$3/manifest"; local p; for p in $SB_MADE; do mkdir -p "$3/$p"; done; echo "$3" >"$T/sb_dir"; }
}
test_rt_server_backup_ok() {
    _sb_fake "tool users" "tool users"
    rt_work >/dev/null
    assert_contains "$(_rt_out)" " OK server backup" "ok"
    assert_false "temp folder gone" test -d "$(cat "$T/sb_dir")"
}
test_rt_server_backup_missing_part() {
    _sb_fake "tool users" "tool"
    rt_work >/dev/null
    assert_contains "$(_rt_out)" "FAILED server backup - part users missing" "failed"
}
test_rt_server_backup_wrong_key() {
    _sb_fake "tool" "tool"; sb_open() { SB_REASON="wrong key or damaged file"; return 1; }
    rt_work >/dev/null
    assert_contains "$(_rt_out)" "FAILED server backup - wrong key or damaged file" "failed"
}
test_rt_nothing_to_test_sends_nothing() {
    rt_work >/dev/null
    assert_eq "" "$(_rt_out)" "no result"; assert_eq "" "$(_tg)" "no message"
}
test_rt_timeout_recorded() {
    _rt_work_cmd() { return 124; }
    rt_cli >/dev/null
    assert_contains "$(_rt_out)" " FAILED took longer than 2 hours" "recorded"
    assert_contains "$(_tg)" "Restore test FAILED: took longer than 2 hours." "told"
}
test_rt_cli_runs_the_work_with_timeout() {
    rt_cli >/dev/null
    assert_contains "$(cat "$T/timeout.log")" "timeout 7200 /bin/bash /src/server-manager.sh --restore-test-work" "timeout"
}
test_rt_second_run_refused_while_locked() {
    ( flock 9; sleep 3 ) 9>>"$STATE_DIR/restore-test.lock" & sleep 0.3
    assert_eq "a restore test is already running" "$(rt_cli)" "refused"
    assert_eq "" "$(cat "$T/timeout.log")" "not started"
    wait
}
test_rt_alerts_run_starts_it_when_due() {
    _only; RESTORE_TEST="$(date -d yesterday +%a) 00:00"; alerts_save
    date -d '-8 days' +%s >"$AL_STATE/restore_test_at"
    _rt_spawn() { echo spawn >>"$T/spawn.log"; }
    alerts_run >/dev/null; alerts_run >/dev/null
    assert_eq 1 "$(wc -l <"$T/spawn.log")" "started once"
}

# --- Task 7: morning report -------------------------------------------------------------
_rep() { alerts_load; security_updates_count() { echo "${SEC:-0}"; }; disk_usage_list() { echo "62 /"; }; al_report_text; }
_active() { printf '%s %s\n%s\n' "$(date +%s)" "$(date +%s)" "$2" >"$AL_STATE/active/$1"; }

test_report_all_good() {
    local r; r=$(_rep)
    assert_eq "☀️ $(hostname) - $(date '+%a %d %b')" "$(head -n1 <<<"$r")" "first line"
    assert_contains "$r" "✅ All good" "all good"
    assert_not_contains "$r" "⚠️" "nothing to do"
    assert_contains "$r" "Disk: / 62% (" "disk line"
}
test_report_active_problem_on_top() {
    _active disk-_ "Disk / is 95% full (limit 90%). Free space: Disk Manager."
    local r; r=$(_rep)
    assert_eq "⚠️ Disk / is 95% full (limit 90%). Free space: Disk Manager." "$(sed -n 2p <<<"$r")" "on top"
    assert_contains "$r" "✅ Nothing else needs you." "rest ok"
}
_db_on() { mkdir -p "$DB_DIR"; touch "$DB_COMPOSE"; echo "DB_SCHEDULE=03:00" >"$DB_CONF"; }
test_report_db_backup_failed() {
    _db_on; echo "$(date +%F) 03:00 FAILED shop" >"$STATE_DIR/db-last-backup"
    assert_contains "$(_rep)" "⚠️ Database backup FAILED 03:00: shop. See: Database > Backup now." "failed"
}
test_report_db_backup_too_old() {
    _db_on; echo "$(date -d '-3 days' +%F) 03:00 OK 1 database(s)" >"$STATE_DIR/db-last-backup"
    assert_contains "$(_rep)" "⚠️ Database backup is 3 days old. See: Database > Backup schedule." "old"
}
test_report_db_backup_never_ran() {
    _db_on
    assert_contains "$(_rep)" "⚠️ Database backup has not run yet. See: Database > Backup schedule." "never"
}
test_report_server_backup_partial() {
    echo "SB_SCHEDULE=03:30" >"$SB_CONF"
    echo "$(date +%F) 03:30 PARTIAL: no database dump (x) - 1M, Drive: OK" >"$STATE_DIR/server-last-backup"
    local r; r=$(_rep)
    assert_contains "$r" "⚠️ Server backup PARTIAL 03:30: no database dump (x) - 1M, Drive: OK. See: Server backup." "partial"
    assert_contains "$r" "Backups: Server PARTIAL 03:30" "backups line"
}
test_report_backups_line() {
    _db_on; echo "$(date +%F) 03:00 OK 1 database(s)" >"$STATE_DIR/db-last-backup"
    echo "SB_SCHEDULE=03:30" >"$SB_CONF"; echo "$(date -d yesterday +%F) 03:30 OK 5M, Drive: OK" >"$STATE_DIR/server-last-backup"
    assert_contains "$(_rep)" "Backups: DB OK 03:00 · Server OK $(date -d yesterday '+%d %b') 03:30" "line"
}
test_report_no_backup_lines_without_db() {
    assert_not_contains "$(_rep)" "Backups:" "no line"
}
test_report_restore_failed() {
    echo "2026-12-27 05:00 FAILED shop - 2 of 3 tables" >"$STATE_DIR/restore-test-last"
    local r; r=$(_rep)
    assert_contains "$r" "⚠️ Restore test FAILED 2026-12-27 05:00: shop - 2 of 3 tables. See: Alerts > Restore test." "warn"
    assert_contains "$r" "Restore test: FAILED 2026-12-27 05:00 (shop - 2 of 3 tables)" "line"
}
test_report_restore_not_run_yet() {
    assert_contains "$(_rep)" "Restore test: not run yet (Sun 05:00)" "not yet"
}
test_report_updates_not_twice() {
    _active secupd "3 security updates are waiting. Install: Updates."
    SEC=3; local r; r=$(_rep)
    assert_eq 1 "$(grep '⚠️' <<<"$r" | grep -c 'security updates')" "one warning"
    assert_contains "$r" "Updates: 3 security updates waiting" "updates line"
}
test_report_updates_warn() {
    SEC=2; assert_contains "$(_rep)" "⚠️ 2 security updates waiting. Install: Updates." "warn"
}
test_report_last_24h_counts() {
    { echo "$(date -d '-30 hours' '+%F %T') [root] ALERT sent: old one"
      echo "$(date -d '-2 hours' '+%F %T') [root] ALERT sent: Disk / is 95% full"
      echo "$(date -d '-1 hours' '+%F %T') [root] ALERT sent: SSH login: root from 1.2.3.4 (publickey)"
      echo "$(date -d '-1 hours' '+%F %T') [root] ALERT sent: Server started (booted x)"
      echo "$(date -d '-1 hours' '+%F %T') [root] ALERT resolved: Disk / is 95% full"; } >"$LOG_FILE"
    _active disk-_ "x"
    assert_contains "$(_rep)" "Last 24 h: 1 alerts (1 still open), 1 SSH login(s), rebooted 1x" "counts"
}
test_report_without_log_file() {
    rm -f "$LOG_FILE"
    assert_contains "$(_rep)" "Last 24 h: 0 alerts (0 still open), 0 SSH login(s), rebooted 0x" "zeros"
}
test_report_containers_line() {
    _ct "/web|running|false|0|false||0|always"
    assert_contains "$(_rep)" "Containers: 1 running · 0 problems" "line"
    DOCKER_DOWN=1; assert_contains "$(_rep)" "Containers: Docker is not running" "down"
}
test_report_short() {
    _active a "one"; _active b "two"; _active c "three"; _db_on; SEC=4
    echo "SB_SCHEDULE=03:30" >"$SB_CONF"
    (( $(_rep | wc -l) <= 15 )) || _fail "too long: $(_rep | wc -l) lines"
}
test_daily_report_sends_morning_report() {
    _only; DAILY_REPORT=00:00; alerts_save
    security_updates_count() { echo 0; }
    alerts_run >/dev/null
    assert_contains "$(_tg)" "☀️" "sent"
    assert_not_contains "$(_tg)" "Daily report -" "old report gone"
    assert_eq "$(date +%F)" "$(cat "$AL_STATE/daily_sent")" "once a day"
}

# --- Task 8: menus ----------------------------------------------------------------------
test_restore_menu_sets_time() {
    alerts_load
    ANSWERS=$'when\nTue 04:30\n<cancel>' alerts_restore_menu
    alerts_load; assert_eq "Tue 04:30" "$RESTORE_TEST" "saved"
    assert_true "start remembered" test -s "$AL_STATE/restore_test_at"
    assert_false "not due right away" rt_due
}
test_restore_menu_rejects_bad_time() {
    alerts_load
    ANSWERS=$'when\nSunday\n<cancel>' alerts_restore_menu
    assert_contains "$(cat "$T/ui.log")" "Day HH:MM" "explains"
    alerts_load; assert_eq "Sun 05:00" "$RESTORE_TEST" "unchanged"
}
test_restore_menu_off() {
    alerts_load
    ANSWERS=$'when\noff\n<cancel>' alerts_restore_menu
    alerts_load; assert_eq off "$RESTORE_TEST" "off"
}
test_restore_menu_shows_last_and_runs_now() {
    alerts_load; echo "2026-12-27 05:00 OK 1 database" >"$STATE_DIR/restore-test-last"
    _rt_work_cmd() { echo working; }
    ANSWERS=$'run\n<cancel>' alerts_restore_menu
    assert_contains "$(cat "$T/ui.log")" "Last result: 2026-12-27 05:00 OK 1 database" "header"
    assert_contains "$(cat "$T/ui.log")" "Runs only while alerts are ON." "note"
    assert_contains "$(cat "$T/ui.log")" "MSG Restore test" "result shown"
}
test_choose_saves_new_ticks() {
    alerts_load
    ANSWERS="A_DISK" alerts_choose
    alerts_load; assert_eq 0 "$A_DOCKER" "docker off"; assert_eq 0 "$A_FORECAST" "forecast off"; assert_eq 1 "$A_DISK" "disk on"
    assert_contains "$(cat "$T/check.args")" "A_DOCKER" "listed"
    assert_contains "$(cat "$T/ui.log")" "Checks run only while alerts are ON." "note"
}
test_limits_forecast_days_range() {
    alerts_load
    ANSWERS=$'FORECAST_DAYS\n400\nFORECAST_DAYS\n30\n<cancel>' alerts_limits
    assert_contains "$(cat "$T/ui.log")" "Use a number from 1 to 365" "range"
    alerts_load; assert_eq 30 "$FORECAST_DAYS" "saved"
}
test_alerts_menu_lists_restore_test() {
    command() { [[ $2 == curl ]] && return 0; builtin command "$@"; }
    ANSWERS="" alerts_menu
    assert_contains "$(cat "$T/menu.args")" "Restore test - weekly proof backups restore (now: Sun 05:00)" "item"
    assert_contains "$(cat "$T/menu.args")" "Daily report - what needs doing, each day (now: 08:00)" "daily"
}

# --- final review fixes -----------------------------------------------------------------
# C1: under systemd the test runs as its own unit (not killed with the Alerts unit)
test_fix_spawn_uses_systemd_run() {
    has_systemd() { return 0; }
    systemd-run() { echo "systemd-run $*" >>"$T/spawn.log"; }
    _rt_spawn
    assert_contains "$(cat "$T/spawn.log")" "systemd-run --unit=server-manager-restore-test --collect --quiet /bin/bash /src/server-manager.sh --restore-test" "own unit"
}
# I1: the child must not keep the Alerts lock (fd 9)
test_fix_spawn_closes_alerts_lock() {
    has_systemd() { return 1; }
    setsid() { { [[ -e /proc/$BASHPID/fd/9 ]] && echo open || echo closed; } >>"$T/spawn.log"; }
    exec 9>"$T/lk"
    _rt_spawn; sleep 0.3
    assert_eq closed "$(cat "$T/spawn.log")" "fd 9 closed"
}
# I3: alert files from before the _al_safe fix ("disk-__") are renamed, no false RESOLVED
test_fix_old_keys_migrated() {
    _only A_DISK; disk_usage_list() { echo "95 /"; }
    printf "%s %s\nDisk / is 95%% full (limit 90%%). Free space: Disk Manager.\n" "$(date +%s)" "$(date +%s)" >"$AL_STATE/active/disk-__"
    alerts_run >/dev/null
    assert_not_contains "$(_tg)" "RESOLVED" "no false resolved"
    assert_not_contains "$(_tg)" "PROBLEM" "not sent again"
    assert_true "renamed" test -f "$AL_STATE/active/disk-_"
    printf '1 1\nx\n' >"$AL_STATE/active/svc-a_"
    _al_migrate_keys
    assert_true "only once" test -f "$AL_STATE/active/svc-a_"
}
# I4: a container gone between ps and inspect is not "Docker is not running"
test_fix_inspect_partial_is_not_docker_down() {
    mkdir -p "$DB_DIR"; touch "$DB_COMPOSE"
    _ct "/server-manager-postgres|running|false|0|false|healthy|0|unless-stopped" "/web|exited|false|1|false||0|always"
    INSPECT_RC=1 _pass
    assert_not_contains "$(_tg)" "Docker is not running" "no false docker-down"
    assert_contains "$(_tg)" "Container web is down" "partial output used"
}
# I2: free disk is measured where PostgreSQL keeps its data, and the live size counts
test_fix_free_disk_uses_live_db_size() {
    _pg shop; _dump shop 1000
    local sql_reply; _docker_reply_pg=$(declare -f _docker_reply)
    eval "${_docker_reply_pg/_docker_reply/_docker_reply_inner}"
    _docker_reply() { [[ $(cat "$T/last_stdin" 2>/dev/null) == "SELECT pg_database_size('shop');" && $* == *psql* ]] && { echo 12000000000; return 0; }; _docker_reply_inner "$@"; }
    _rt_free_bytes() { echo "$1" >>"$T/free.args"; echo 10000000000; }
    rt_work >/dev/null
    assert_contains "$(_rt_out)" "shop - not enough free disk" "12 GB live db does not fit 10 GB"
    assert_eq "$DB_DATA" "$(head -n1 "$T/free.args")" "measured on the PostgreSQL data folder"
}
# I5: a killed run drops its test copy at once, and test copies are not backed up
test_fix_timeout_drops_test_copies() {
    _pg shop smtest_shop; echo smtest_shop >"$STATE_DIR/restore-test-made"
    _rt_work_cmd() { return 124; }
    rt_cli >/dev/null
    assert_contains "$(cat "$T/stdin.log")" "DROP DATABASE smtest_shop" "dropped"
    assert_eq "" "$(cat "$STATE_DIR/restore-test-made")" "list cleared"
}
test_fix_db_backup_skips_test_copies() {
    _pg shop smtest_shop; echo smtest_shop >"$STATE_DIR/restore-test-made"
    db_backup_one() { echo "$1" >>"$T/dumped"; echo "$DB_BACKUP_DIR/${1}_x.dump"; }
    db_backup_run >/dev/null 2>&1
    assert_eq "shop" "$(cat "$T/dumped")" "only the real database"
}
test_fix_db_backup_keeps_real_smtest_db() {
    _pg shop smtest_mine
    db_backup_one() { echo "$1" >>"$T/dumped"; echo "$DB_BACKUP_DIR/${1}_x.dump"; }
    db_backup_run >/dev/null 2>&1
    assert_eq "shop
smtest_mine" "$(cat "$T/dumped")" "a real smtest_ database is still backed up"
}
# I6: the server backup is opened next to the backups, with a space check, and cleaned
test_fix_server_open_in_sb_dir() {
    _sb_fake "tool" "tool"; mkdir -p "$SB_DIR"; truncate -s 1000 "$SB_DIR/web-2026-12-27_0330.tar.gz.gpg"
    rt_work >/dev/null
    assert_contains "$(cat "$T/sb_dir")" "$SB_DIR/.rt." "work folder next to the backups"
    assert_eq "" "$(compgen -G "$SB_DIR/.rt.*")" "cleaned"
}
test_fix_server_open_needs_free_disk() {
    _sb_fake "tool" "tool"; mkdir -p "$SB_DIR"; truncate -s 1000 "$SB_DIR/web-2026-12-27_0330.tar.gz.gpg"
    _rt_sb_free_bytes() { echo 2999; }
    rt_work >/dev/null
    assert_contains "$(_rt_out)" "server backup - not enough free disk" "skipped"
    assert_eq "" "$(cat "$T/sb_dir" 2>/dev/null)" "not opened"
}
test_fix_timeout_removes_open_backup() {
    mkdir -p "$SB_DIR/.rt.abc/db"; echo secret >"$SB_DIR/.rt.abc/db/x.dump"
    _rt_work_cmd() { return 124; }
    rt_cli >/dev/null
    assert_false "decrypted files gone" test -e "$SB_DIR/.rt.abc"
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
