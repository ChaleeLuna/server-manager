# shellcheck shell=bash
# =============================================================================
#  12-alerts/alerts.sh - alert rules, the background check (run by a systemd
#  timer every 2 minutes: server-manager.sh --alerts-run) and its schedule
#
#  Problems (disk full, service down ...) are sent once when they start, again
#  every REPEAT_HOURS while they last, and once more when they are resolved.
#  Events (SSH login, reboot, OOM kill) are sent once.
# =============================================================================

AL_CONF="$CONF_DIR/alerts.conf"
AL_STATE="$STATE_DIR/alerts"
AL_UNIT=server-manager-alerts
AL_CRON=/etc/cron.d/server-manager-alerts
AL_INTERVAL=2                                   # minutes

# setting = default                 (kept in $AL_CONF, edited from the Alerts menu)
AL_KEYS=(A_DISK A_RAM A_CPU A_SWAP A_SERVICE A_SSHLOGIN A_SSHFAIL A_REBOOT A_OOM A_UPDATES A_URLS
         A_DOCKER A_FORECAST
         DISK_PCT RAM_FREE_PCT LOAD_PER_CORE SWAP_PCT SSHFAIL_COUNT REPEAT_HOURS DAILY_REPORT URLS
         FORECAST_DAYS RESTORE_TEST)
alerts_defaults() {
    A_DISK=1 A_RAM=1 A_CPU=1 A_SWAP=0 A_SERVICE=1 A_SSHLOGIN=1 A_SSHFAIL=1 A_REBOOT=1 A_OOM=1 A_UPDATES=1 A_URLS=1
    A_DOCKER=1 A_FORECAST=1 FORECAST_DAYS=14 RESTORE_TEST="Sun 05:00"
    DISK_PCT=90 RAM_FREE_PCT=10 LOAD_PER_CORE=2 SWAP_PCT=80 SSHFAIL_COUNT=50 REPEAT_HOURS=6
    DAILY_REPORT="08:00" URLS=""
}

alerts_load() {
    alerts_defaults
    [[ -f $AL_CONF ]] || return 0
    local k v
    while IFS='=' read -r k v; do
        case $k in
            A_*)          [[ $v =~ ^[01]$ ]] && printf -v "$k" '%s' "$v" ;;
            DISK_PCT|RAM_FREE_PCT|SWAP_PCT|SSHFAIL_COUNT|REPEAT_HOURS)
                          [[ $v =~ ^[0-9]{1,4}$ ]] && printf -v "$k" '%s' "$v" ;;
            LOAD_PER_CORE) [[ $v =~ ^[0-9]{1,2}(\.[0-9])?$ ]] && LOAD_PER_CORE=$v ;;
            DAILY_REPORT) [[ -z $v || $v =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] && DAILY_REPORT=$v ;;
            URLS)         [[ $v =~ ^[A-Za-z0-9:/._?=\&%~+@#\ -]*$ ]] && URLS=$v ;;
            FORECAST_DAYS) [[ $v =~ ^[0-9]{1,3}$ ]] && (( 10#$v >= 1 && 10#$v <= 365 )) && FORECAST_DAYS=$(( 10#$v )) ;;
            RESTORE_TEST) [[ $v == off || $v =~ ^(Mon|Tue|Wed|Thu|Fri|Sat|Sun)\ ([01][0-9]|2[0-3]):[0-5][0-9]$ ]] && RESTORE_TEST=$v ;;
        esac
    done <"$AL_CONF"
}

alerts_save() {
    local k
    mkdir -p "$CONF_DIR"
    { echo "# server-manager alert settings - edit from the menu: Alerts"
      for k in "${AL_KEYS[@]}"; do printf '%s=%s\n' "$k" "${!k}"; done; } >"$AL_CONF"
    chmod 600 "$AL_CONF"
}

# ---- schedule ------------------------------------------------------------------------------
alerts_enabled() {
    if has_systemd; then systemctl is-enabled "$AL_UNIT.timer" >/dev/null 2>&1
    else [[ -f $AL_CRON ]]; fi
}

alerts_enable() {
    local self="$BASE_DIR/server-manager.sh"
    if has_systemd; then
        cat >"/etc/systemd/system/$AL_UNIT.service" <<EOF
# Created by server-manager (Alerts). Turn off from the menu: Alerts.
[Unit]
Description=server-manager - check the server and send Telegram alerts
After=network-online.target

[Service]
Type=oneshot
ExecStart=/bin/bash "$self" --alerts-run
Nice=10
EOF
        cat >"/etc/systemd/system/$AL_UNIT.timer" <<EOF
# Created by server-manager (Alerts)
[Unit]
Description=server-manager alerts every $AL_INTERVAL minutes

[Timer]
OnBootSec=1min
OnUnitActiveSec=${AL_INTERVAL}min
AccuracySec=15s

[Install]
WantedBy=timers.target
EOF
        systemctl daemon-reload
        systemctl enable --now "$AL_UNIT.timer" >/dev/null 2>&1 || return 1
    else
        echo "*/$AL_INTERVAL * * * * root /bin/bash \"$self\" --alerts-run >/dev/null 2>&1" >"$AL_CRON"
    fi
    log "alerts: ON (every $AL_INTERVAL min)"
}

alerts_disable() {
    if has_systemd; then
        systemctl disable --now "$AL_UNIT.timer" >/dev/null 2>&1
        rm -f "/etc/systemd/system/$AL_UNIT.timer" "/etc/systemd/system/$AL_UNIT.service"
        systemctl daemon-reload
    fi
    rm -f "$AL_CRON"
    log "alerts: OFF"
}

alerts_last_run() { [[ -f $AL_STATE/last_run ]] && date -d "@$(cat "$AL_STATE/last_run")" '+%d %b %H:%M'; }
alerts_active_count() { find "$AL_STATE/active" -type f 2>/dev/null | wc -l; }

# one line for the dashboard
alerts_status_line() {
    local color="${1:-1}" G="" Y="" N=""
    (( color )) && { G=$'\e[32m' Y=$'\e[33m' N=$'\e[0m'; }
    if alerts_enabled && [[ -f $TG_CONF ]]; then
        printf '%sTelegram ON%s  last check %s   active problems: %s' "$G" "$N" "$(alerts_last_run || echo never)" "$(alerts_active_count)"
    else
        printf '%sTelegram alerts OFF%s  (menu: Alerts)' "$Y" "$N"
    fi
}

# ---- sending helpers ------------------------------------------------------------------------
_al_host() { hostname | tg_html; }
_al_time() { date '+%a %d %b %H:%M %Z'; }
_al_safe() { printf '%s' "$1" | tr -c 'A-Za-z0-9._@-' '_' | cut -c1-80; }

AL_SEEN=()
AL_REPORT=()           # what this run did (shown by "Check now", written to the journal)

# alert_problem <key> <text> [repeat hours]
alert_problem() {
    local key; key=$(_al_safe "$1")
    local text="$2" repeat="${3:-$REPEAT_HOURS}" f="$AL_STATE/active/$key" now first last
    now=$(date +%s); AL_SEEN+=("$key")
    if [[ -f $f ]]; then
        read -r first last <"$f"
        if (( repeat > 0 && now - last >= repeat * 3600 )); then
            if tg_send "🔁 <b>$(_al_host)</b> STILL A PROBLEM
$(tg_html <<<"$text")
<i>since $(date -d "@$first" '+%d %b %H:%M')</i>"; then
                printf '%s %s\n%s\n' "$first" "$now" "$text" >"$f"
                AL_REPORT+=("reminder sent: $text")
            fi
        else
            AL_REPORT+=("still active (already sent): $text")
        fi
    else
        if tg_send "🔴 <b>$(_al_host)</b> PROBLEM
$(tg_html <<<"$text")
<i>$(_al_time)</i>"; then
            printf '%s %s\n%s\n' "$now" "$now" "$text" >"$f"
            log "ALERT sent: $text"
            AL_REPORT+=("ALERT sent: $text")
        else
            AL_REPORT+=("could not send: $text ($TG_LAST_ERROR)")
        fi
    fi
}

# alert_event <emoji> <text>
alert_event() {
    if tg_send "$1 <b>$(_al_host)</b>
$(tg_html <<<"$2")
<i>$(_al_time)</i>"; then
        log "ALERT sent: $2"; AL_REPORT+=("sent: $2")
    else
        AL_REPORT+=("could not send: $2 ($TG_LAST_ERROR)")
    fi
}

# problems that were not seen in this run are resolved (only for checks that ran)
_al_resolve() {
    local f key text first seen k
    for f in "$AL_STATE"/active/*; do
        [[ -f $f ]] || continue
        key=${f##*/}; seen=0
        for k in "${AL_SEEN[@]}"; do [[ $k == "$key" ]] && { seen=1; break; }; done
        (( seen )) && continue
        text=$(sed -n 2p "$f"); read -r first _ <"$f"
        if _al_check_on "$key"; then
            tg_send "✅ <b>$(_al_host)</b> RESOLVED
$(tg_html <<<"$text")
<i>lasted $(( ($(date +%s) - first) / 60 )) min</i>" || continue
            AL_REPORT+=("resolved sent: $text")
            log "ALERT resolved: $text"
        fi
        rm -f "$f"
    done
}
_al_check_on() { # is the check that owns this key enabled?
    case $1 in
        disk-forecast-*) (( A_FORECAST )) ;; ct-*|docker-down) (( A_DOCKER )) ;;
        disk-*) (( A_DISK )) ;; ram) (( A_RAM )) ;; cpu) (( A_CPU )) ;; swap) (( A_SWAP )) ;;
        svc-*) (( A_SERVICE )) ;; secupd|reboot) (( A_UPDATES )) ;; url-*) (( A_URLS )) ;;
        *) return 1 ;;
    esac
}

# ---- the checks ----------------------------------------------------------------------------
_al_new_log_lines() { # <since epoch> sshd|kernel : log lines written since the last run
    local since="$1" what="$2"
    if has_journal; then
        if [[ $what == kernel ]]; then journalctl -q --no-pager -k -S "@$since" 2>/dev/null
        else journalctl -q --no-pager -S "@$since" -t sshd -t sshd-session 2>/dev/null; fi
    elif [[ $what == sshd ]]; then
        # auth.log: remember how far we read (byte offset), start over after log rotation
        local f off size; f=$(first_file /var/log/auth.log /var/log/secure) || return
        size=$(stat -c %s "$f"); off=$(cat "$AL_STATE/authlog_offset" 2>/dev/null || echo "$size")
        (( off > size )) && off=0
        tail -c +"$(( off + 1 ))" "$f"
        echo "$size" >"$AL_STATE/authlog_offset"
    fi
}

alerts_checks() {
    local since="$1" now; now=$(date +%s)
    local ram avail swap sfree pct c l5 m p s line

    if (( A_DISK )); then
        while read -r p m; do
            (( p >= DISK_PCT )) && alert_problem "disk-$m" "Disk $m is ${p}% full (limit ${DISK_PCT}%). Free space: Disk Manager."
        done < <(disk_usage_list)
    fi
    if (( A_RAM )); then
        ram=$(ram_kb); avail=$(avail_kb)
        (( avail * 100 < ram * RAM_FREE_PCT )) && alert_problem ram "RAM almost full: only $(human_kb "$avail") of $(human_kb "$ram") free (limit ${RAM_FREE_PCT}%)."
    fi
    if (( A_CPU )); then
        c=$(cores); read -r _ l5 _ </proc/loadavg
        awk -v l="$l5" -v c="$c" -v k="$LOAD_PER_CORE" 'BEGIN {exit !(l > c * k)}' \
            && alert_problem cpu "CPU overloaded: load $l5 on $c cores (limit $LOAD_PER_CORE per core). Top: $(ps -eo comm= --sort=-pcpu | head -n 3 | xargs)"
    fi
    if (( A_SWAP )); then
        swap=$(swap_kb); sfree=$(swapfree_kb)
        if (( swap > 0 )); then
            pct=$(( (swap - sfree) * 100 / swap ))
            (( pct >= SWAP_PCT )) && alert_problem swap "Swap ${pct}% used - the server is short on RAM."
        fi
    fi
    if (( A_SERVICE )); then
        for s in $(failed_services); do
            alert_problem "svc-$s" "Service $s has FAILED. See: Live Status > Services > Failed services."
        done
    fi
    if (( A_UPDATES )); then
        local sec; sec=$(cached alertsec 21600 security_updates_count)
        (( ${sec:-0} > 0 )) && alert_problem secupd "$sec security updates are waiting. Install: Updates." 24
        [[ -f /var/run/reboot-required ]] && alert_problem reboot "A reboot is needed to finish updates." 24
    fi
    if (( A_URLS )) && [[ -n $URLS ]]; then
        local u code fails ff
        for u in $URLS; do
            code=$(curl -s -o /dev/null -L --max-time 15 -w '%{http_code}' "$u" 2>/dev/null)
            ff="$AL_STATE/urlfail-$(_al_safe "$u")"
            if [[ $code =~ ^[23] ]]; then
                rm -f "$ff"
            else
                fails=$(( $(cat "$ff" 2>/dev/null || echo 0) + 1 )); echo "$fails" >"$ff"
                # 2 failed checks in a row = down (ignores one slow answer)
                if (( fails >= 2 )); then
                    alert_problem "url-$u" "Website DOWN: $u ($( [[ $code == 000 ]] && echo "no answer" || echo "HTTP $code"))"
                else
                    AL_SEEN+=("$(_al_safe "url-$u")")       # keep an open alert open
                fi
            fi
        done
    fi

    (( A_FORECAST )) && al_forecast_check
    (( A_DOCKER )) && al_containers_check

    # ---- events since the last run
    local lines
    if (( A_SSHLOGIN || A_SSHFAIL )); then
        lines=$(_al_new_log_lines "$since" sshd)
        if (( A_SSHLOGIN )); then
            while read -r line; do
                [[ -n $line ]] && alert_event "🔑" "SSH login: $line"
            done < <(grep -oE 'Accepted [a-z-]+ for [^ ]+ from [^ ]+' <<<"$lines" \
                        | awk '{print $4 " from " $6 " (" $2 ")"}' | head -n 5)
        fi
        if (( A_SSHFAIL )); then
            local n top
            n=$(grep -cE 'Failed password|Invalid user' <<<"$lines")
            # at most one warning per hour
            if (( n >= SSHFAIL_COUNT )) && (( now - $(cat "$AL_STATE/sshfail_sent" 2>/dev/null || echo 0) > 3600 )); then
                top=$(grep -E 'Failed password|Invalid user' <<<"$lines" | grep -oE 'from [0-9a-fA-F.:]+' \
                      | sort | uniq -c | sort -rn | head -n 3 | awk '{printf "%s (%d) ", $3, $1}')
                alert_event "⚠️" "$n failed SSH logins in the last $(( (now - since) / 60 + 1 )) min. Top IPs: $top
Protect: Security > fail2ban, SSH Manager > password login off."
                echo "$now" >"$AL_STATE/sshfail_sent"
            fi
        fi
    fi
    if (( A_REBOOT )); then
        local boot; boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
        if [[ -f $AL_STATE/boot_id && $boot != "$(cat "$AL_STATE/boot_id")" ]]; then
            alert_event "🔄" "Server started (booted $(uptime -s 2>/dev/null))."
        fi
        echo "$boot" >"$AL_STATE/boot_id"
    fi
    if (( A_OOM )); then
        while read -r line; do
            [[ -n $line ]] && alert_event "💥" "Out of memory - the kernel killed: $line. See: RAM Manager."
        done < <(_al_new_log_lines "$since" kernel | grep -oE 'Killed process [0-9]+ \([^)]+\)' | awk '{print $4}' | tr -d '()' | sort -u | head -n 5)
    fi
}

alerts_daily_report() {
    [[ -n $DAILY_REPORT ]] || return 0
    local today; today=$(date +%F)
    [[ $(date +%H:%M) > "$DAILY_REPORT" || $(date +%H:%M) == "$DAILY_REPORT" ]] || return 0
    [[ $(cat "$AL_STATE/daily_sent" 2>/dev/null) == "$today" ]] && return 0
    if alerts_morning_report; then
        echo "$today" >"$AL_STATE/daily_sent"
        AL_REPORT+=("daily report sent")
    fi
}

# alert files from before v1.6.0 got one "_" too many at the end of their key (a here-string
# newline): rename them once, so open problems stay open instead of a false RESOLVED
_al_migrate_keys() {
    [[ -f $AL_STATE/keys-v2 ]] && return 0
    local f
    for f in "$AL_STATE"/active/*_; do
        [[ -f $f ]] || continue
        if [[ -e ${f%_} ]]; then rm -f "$f"; else mv -f "$f" "${f%_}"; fi
    done
    : >"$AL_STATE/keys-v2"
}

# Entry point of the timer:  server-manager.sh --alerts-run
alerts_run() {
    mkdir -p "$AL_STATE/active"; chmod 700 "$AL_STATE"
    exec 9>"$AL_STATE/lock"
    flock -n 9 || { echo "another check is still running"; return 0; }
    _al_migrate_keys
    tg_load || { echo "Telegram is not set up (menu: Alerts)"; return 1; }
    alerts_load
    local now since
    now=$(date +%s)
    since=$(cat "$AL_STATE/last_run" 2>/dev/null || echo $(( now - AL_INTERVAL * 60 )))
    (( now - since > 3600 )) && since=$(( now - 3600 ))     # after a long pause: only the last hour
    AL_SEEN=(); AL_REPORT=()
    alerts_checks "$since"
    _al_resolve
    if declare -F rt_due >/dev/null && rt_due; then rt_start; AL_REPORT+=("restore test started"); fi
    alerts_daily_report
    echo "$now" >"$AL_STATE/last_run"
    (( ${#AL_REPORT[@]} )) || AL_REPORT=("all good - nothing to send")
    printf '%s\n' "${AL_REPORT[@]}"
}
