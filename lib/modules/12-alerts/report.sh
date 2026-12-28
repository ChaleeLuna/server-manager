# shellcheck shell=bash
# =============================================================================
#  12-alerts/report.sh - the short morning report (Alerts > Daily report)
#  ⚠️ lines first, one for each thing that needs the owner, with the menu to go
#  to; then one line each for the last 24 h, backups, restore test, disk,
#  containers and updates. Meant to fit one phone screen.
# =============================================================================

AL_BACKUP_OLD_DAYS=2        # a scheduled backup older than this is a ⚠️

_al_days_ago() { echo $(( ($(date -d "$(date +%F)" +%s) - $(date -d "$1" +%s)) / 86400 )); }

# _al_when <YYYY-MM-DD> <HH:MM>  - "03:00" today, else "27 Dec 03:00"
_al_when() { if [[ $1 == "$(date +%F)" ]]; then echo "$2"; else echo "$(date -d "$1" '+%d %b') $2"; fi; }

# _al_backup_warn <label> <last-backup file> <see>  - a ⚠️ line, or nothing
_al_backup_warn() {
    local label=$1 f=$2 see=$3 d t res rest n
    if [[ ! -s $f ]]; then echo "⚠️ $label backup has not run yet. See: $see"; return; fi
    read -r d t res rest <"$f"; res=${res%:}
    case $res in
        FAILED|PARTIAL) echo "⚠️ $label backup $res $(_al_when "$d" "$t"): ${rest%.}. See: $see" ;;
        *) n=$(_al_days_ago "$d")
           (( n > AL_BACKUP_OLD_DAYS )) && echo "⚠️ $label backup is $n days old. See: $see" ;;
    esac
    return 0
}

# _al_backup_short <label> <file>  - "DB OK 03:00"
_al_backup_short() {
    local d t res
    [[ -s $2 ]] || { echo "$1 never"; return; }
    read -r d t res _ <"$2"
    echo "$1 ${res%:} $(_al_when "$d" "$t")"
}

_al_active_has() { [[ -f $AL_STATE/active/$1 ]]; }

al_report_text() {
    local warn=() f line db_on=0 sb_on=0 sec r d t res rest since a=0 s=0 b=0 disks="" p m
    if declare -F db_installed >/dev/null && db_installed; then db_load; db_on=1; fi
    if declare -F sb_load >/dev/null; then sb_load; [[ $SB_SCHEDULE != off ]] && sb_on=1; fi

    for f in "$AL_STATE"/active/*; do
        [[ -f $f ]] && warn+=("⚠️ $(sed -n 2p "$f")")
    done
    if (( db_on )) && [[ $DB_SCHEDULE != off ]]; then
        line=$(_al_backup_warn Database "$STATE_DIR/db-last-backup" "Database > Backup schedule.")
        [[ $line == *" FAILED "* || $line == *" PARTIAL "* ]] && line=${line/See: Database > Backup schedule./See: Database > Backup now.}
        [[ -n $line ]] && warn+=("$line")
    fi
    if (( sb_on )); then
        line=$(_al_backup_warn Server "$STATE_DIR/server-last-backup" "Server backup.")
        [[ -n $line ]] && warn+=("$line")
    fi
    r=$(declare -F rt_last >/dev/null && rt_last)
    if [[ -n $r ]]; then
        read -r d t res rest <<<"$r"
        [[ $res == FAILED ]] && warn+=("⚠️ Restore test FAILED $d $t: $rest. See: Alerts > Restore test.")
    fi
    sec=$(cached alertsec 21600 security_updates_count); [[ $sec =~ ^[0-9]+$ ]] || sec=0
    (( sec > 0 )) && ! _al_active_has secupd && warn+=("⚠️ $sec security updates waiting. Install: Updates.")
    [[ -f /var/run/reboot-required ]] && ! _al_active_has reboot && warn+=("⚠️ A reboot is needed to finish updates.")

    echo "☀️ $(hostname) - $(date '+%a %d %b')"
    (( ${#warn[@]} )) && printf '%s\n' "${warn[@]}"
    if (( ${#warn[@]} )); then echo "✅ Nothing else needs you."; else echo "✅ All good"; fi

    since=$(date -d '-24 hours' '+%F %T')
    while IFS= read -r line; do
        [[ ${line:0:19} > "$since" || ${line:0:19} == "$since" ]] || continue
        case $line in
            *"ALERT sent: SSH login:"*)     s=$(( s + 1 )) ;;
            *"ALERT sent: Server started"*) b=$(( b + 1 )) ;;
            *"ALERT sent: "*)               a=$(( a + 1 )) ;;
        esac
    done < <(tail -n 5000 "$LOG_FILE" 2>/dev/null)
    echo "Last 24 h: $a alerts ($(alerts_active_count) still open), $s SSH login(s), rebooted ${b}x"

    if (( db_on || sb_on )); then
        line=""
        (( db_on )) && line=$(_al_backup_short DB "$STATE_DIR/db-last-backup")
        (( sb_on )) && line+="${line:+ · }$(_al_backup_short Server "$STATE_DIR/server-last-backup")"
        echo "Backups: $line"
    fi
    if [[ -n ${RESTORE_TEST:-} && $RESTORE_TEST != off ]]; then
        if [[ -n $r ]]; then read -r d t res rest <<<"$r"; echo "Restore test: $res $d $t${rest:+ ($rest)}"
        else echo "Restore test: not run yet ($RESTORE_TEST)"; fi
    fi
    while read -r p m; do
        [[ -n $m ]] || continue
        disks+="${disks:+ · }$m $p%"
        declare -F al_forecast_text >/dev/null && disks+=" ($(al_forecast_text "$m"))"
    done < <(disk_usage_list)
    [[ -n $disks ]] && echo "Disk: $disks"
    if _dk_have_cmd; then
        if docker_ready; then echo "Containers: $(docker ps -q 2>/dev/null | wc -l) running · $(al_ct_problem_count) problems"
        else echo "Containers: Docker is not running"; fi
    fi
    if (( sec > 0 )); then echo "Updates: $sec security updates waiting"; else echo "Updates: none waiting"; fi
}

# alerts_morning_report  - send it; 0 when Telegram took it
alerts_morning_report() { tg_send "$(al_report_text | tg_html)"; }
