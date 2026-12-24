# shellcheck shell=bash
# =============================================================================
#  50-logs/logs.sh - log pages
# =============================================================================

has_journal() { has_systemd && command -v journalctl >/dev/null; }

# first existing file of the arguments
first_file() { local f; for f in "$@"; do [[ -f $f ]] && { echo "$f"; return 0; }; done; return 1; }

log_file_view() { # file title
    [[ -f $1 ]] || { ui_msg "$2" "Log file $1 does not exist (the program may not be installed)."; return; }
    tail -n "$LOG_LINES" "$1" | or_none "The log is empty." | ui_text "$2: $1"
}

log_errors() {
    if has_journal; then
        journalctl -p err -S -24h --no-pager -q 2>/dev/null | tail -n "$LOG_LINES" \
            | or_none "No errors in the last 24 hours." | ui_text "Errors (last 24 h)"
    else
        grep -hiE 'error|fail|critical' /var/log/syslog /var/log/messages 2>/dev/null | tail -n "$LOG_LINES" \
            | or_none "No errors found." | ui_text "Errors"
    fi
}

log_system() {
    if has_journal; then journalctl --no-pager -q -n "$LOG_LINES" 2>/dev/null | ui_text "System log"
    else log_file_view "$(first_file /var/log/syslog /var/log/messages)" "System log"; fi
}

log_kernel() {
    {
        if has_journal; then journalctl -k --no-pager -q -n "$LOG_LINES" 2>/dev/null
        else dmesg -T 2>/dev/null | tail -n "$LOG_LINES"; fi
    } | or_none "No kernel messages." | ui_text "Kernel messages"
}

log_boot() {
    has_journal || { ui_msg "Boot log" "Needs systemd."; return; }
    {
        echo "Warnings and errors since the last boot ($(uptime -s 2>/dev/null)):"
        echo
        journalctl -b -p warning --no-pager -q 2>/dev/null | tail -n "$LOG_LINES" | or_none "None - the last boot was clean."
    } | ui_text "Boot log"
}

# SSH login lines from the journal or auth.log
_auth_lines() {
    if has_journal && journalctl -q -n1 -t sshd -t sshd-session >/dev/null 2>&1; then
        journalctl -q --no-pager -S -7d -t sshd -t sshd-session 2>/dev/null
    else
        cat "$(first_file /var/log/auth.log /var/log/secure)" 2>/dev/null
    fi
}

log_logins() {
    local lines; lines=$(_auth_lines)
    {
        echo "SSH logins (last 7 days)."
        echo
        echo "SUCCESSFUL LOGINS (last 20)"
        grep -E 'Accepted (password|publickey|keyboard)' <<<"$lines" | tail -n 20 \
            | awk '{for (i = 1; i <= NF; i++) {if ($i == "for") u = $(i + 1); if ($i == "from") ip = $(i + 1); if ($i == "Accepted") m = $(i + 1)}
                    printf "  %s %s %s  %-12s from %-16s (%s)\n", $1, $2, $3, u, ip, m}' | or_none "none"
        echo
        echo "FAILED ATTEMPTS BY IP (top 15)"
        grep -E 'Failed password|Invalid user|authentication failure|Connection closed by invalid' <<<"$lines" \
            | grep -oE 'from [0-9a-fA-F.:]+|rhost=[0-9a-fA-F.:]+' | sed 's/from //; s/rhost=//' \
            | sort | uniq -c | sort -rn | head -n 15 \
            | awk '{printf "  %-18s %6d failed\n", $2, $1}' | or_none "none - no failed logins"
        echo
        echo "USER NAMES ATTACKERS TRIED (top 10)"
        grep -oE 'Invalid user [^ ]+' <<<"$lines" | awk '{print $3}' | sort | uniq -c | sort -rn | head -n 10 \
            | awk '{printf "  %-18s %6d times\n", $2, $1}' | or_none "none"
        echo
        echo "Many failures from one IP? Security > fail2ban bans them automatically,"
        echo "Security > Block an IP address blocks one for good."
    } | ui_text "Logins"
}

log_service() {
    has_journal || { ui_msg "Service log" "Needs systemd. Use 'Open any log file' instead."; return; }
    local items=() unit _a _b _c desc c
    while read -r unit _a _b _c desc; do
        [[ $unit == *.service ]] && items+=("${unit%.service}" "$desc")
    done < <(systemctl list-units --type=service --no-legend --plain 2>/dev/null)
    (( ${#items[@]} )) || { ui_msg "Service log" "No services found."; return; }
    c=$(ui_menu "Service log" "Choose a service:" "${items[@]}") || return
    journalctl -u "$c" --no-pager -q -n "$LOG_LINES" 2>/dev/null | or_none "No log lines for $c." | ui_text "Log: $c"
}

log_web() {
    local items=() f c
    for f in /var/log/nginx/*.log /var/log/apache2/*.log /var/log/httpd/*log; do
        [[ -f $f ]] && items+=("$f" "$(human_kb $(( $(stat -c %s "$f") / 1024 )))  changed $(date -r "$f" '+%F %H:%M')")
    done
    (( ${#items[@]} )) || { ui_msg "Web logs" "No nginx / apache log files found."; return; }
    c=$(ui_menu "Web server logs" "access = every request, error = problems:" "${items[@]}") || return
    if [[ $c == *access* ]]; then web_access_summary "$c"; else log_file_view "$c" "Web log"; fi
}

web_access_summary() { # access log
    local f="$1" c
    c=$(UI_NOTAGS=1 ui_menu "Access log" "$f" \
        summary "Summary - top visitors, pages, errors" \
        raw     "Last lines - the newest $LOG_LINES lines as they are") || return
    [[ $c == raw ]] && { log_file_view "$f" "Access log"; return; }
    {
        echo "Last 10000 requests of $f"
        echo
        echo "TOP VISITOR IPs"
        tail -n 10000 "$f" | awk '{print $1}' | sort | uniq -c | sort -rn | head -n 10 | awk '{printf "  %-40s %6d\n", $2, $1}'
        echo
        echo "STATUS CODES (2xx ok, 3xx redirect, 4xx client error, 5xx SERVER ERROR)"
        tail -n 10000 "$f" | awk '{print $9}' | grep -E '^[0-9]{3}$' | sort | uniq -c | sort -rn | awk '{printf "  %s %6d\n", $2, $1}'
        echo
        echo "TOP PAGES"
        tail -n 10000 "$f" | awk '{print $7}' | sort | uniq -c | sort -rn | head -n 10 | awk '{printf "  %6d %s\n", $1, $2}'
        echo
        echo "SERVER ERRORS (5xx, last 10)"
        tail -n 10000 "$f" | awk '$9 ~ /^5/' | tail -n 10 | cut -c1-160 | or_none "none"
    } | ui_text "Access log summary"
}

log_firewall() {
    local lines
    if has_journal; then lines=$(journalctl -k -q --no-pager -S -7d 2>/dev/null | grep 'UFW BLOCK')
    else lines=$(grep -h 'UFW BLOCK' /var/log/ufw.log /var/log/kern.log 2>/dev/null); fi
    {
        if [[ -z $lines ]]; then
            echo "No blocked connections logged in the last 7 days."
            ufw_active || echo "(The firewall is OFF - Security > Firewall.)"
        else
            echo "Blocked connections, last 7 days: $(wc -l <<<"$lines")"
            echo
            echo "TOP BLOCKED SOURCE IPs"
            grep -oE 'SRC=[^ ]+' <<<"$lines" | cut -d= -f2 | sort | uniq -c | sort -rn | head -n 15 | awk '{printf "  %-40s %6d\n", $2, $1}'
            echo
            echo "TOP TARGETED PORTS"
            grep -oE 'DPT=[0-9]+' <<<"$lines" | cut -d= -f2 | sort | uniq -c | sort -rn | head -n 10 \
                | while read -r n p; do printf '  %-6s %6d  %s\n' "$p" "$n" "$(port_name "$p" tcp)"; done
            echo
            echo "LAST 15"
            tail -n 15 <<<"$lines" | awk '{s = ""; for (i = 4; i <= NF; i++) if ($i ~ /^(SRC|DPT|PROTO)=/) s = s " " $i
                                           print "  " $1 " " $2 " " $3 s}'
        fi
    } | ui_text "Firewall log"
}

log_updates() {
    {
        if [[ -f /var/log/apt/history.log ]]; then
            echo "Package history (newest last):"
            echo
            awk '/^Start-Date/ {d = $2 " " $3}
                 /^Commandline/ {sub(/^Commandline: /, ""); c = $0}
                 /^(Install|Upgrade|Remove|Purge):/ {
                     a = $1; sub(/:$/, "", a); line = $0; sub(/^[A-Za-z]+: /, "", line)
                     n = gsub(/\), /, "), ", line) + 1
                     printf "%s  %-8s %3d pkg  %s\n", d, a, n, substr(c, 1, 40) }' /var/log/apt/history.log | tail -n 60
        elif command -v dnf >/dev/null; then
            dnf history list 2>/dev/null | head -n 40
        else
            echo "No package history found."
        fi
        echo
        echo "AUTOMATIC SECURITY UPDATES (last runs)"
        { grep -hE 'Packages that will be upgraded|All upgrades installed|No packages found' \
              /var/log/unattended-upgrades/unattended-upgrades.log 2>/dev/null | tail -n 20 \
          || journalctl -q -u dnf-automatic-install --no-pager -n 20 2>/dev/null; } | sed 's/^/  /' \
          | or_none "No automatic update has run yet."
    } | ui_text "Package history"
}

log_search() {
    local word
    word=$(ui_input "Search logs" "Word to find (an IP, a user name, an error ...):") || return
    [[ -n $word ]] || return
    ui_info "Search logs" "Searching for '$word'..."
    {
        echo "Lines containing '$word' (newest last, max 200):"
        echo
        {
            has_journal && journalctl --no-pager -q -S -7d 2>/dev/null | grep -iF -- "$word"
            grep -rhiF --include='*.log' --include='syslog' --include='messages' --include='secure' -- "$word" /var/log 2>/dev/null
        } | tail -n 200 | or_none "Nothing found."
    } | ui_text "Search: $word"
}

log_pick_file() {
    local items=() f c
    while read -r f; do
        items+=("$f" "$(human_kb $(( $(stat -c %s "$f") / 1024 )))  $(date -r "$f" '+%m-%d %H:%M')")
    done < <(find /var/log -type f ! -name '*.gz' ! -name '*.[0-9]' ! -name '*.journal*' ! -name 'wtmp' ! -name 'btmp' ! -name 'lastlog' \
                 -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -n 40 | cut -d' ' -f2-)
    (( ${#items[@]} )) || { ui_msg "Log files" "No log files found."; return; }
    c=$(ui_menu "Log files" "Most recently changed first:" "${items[@]}") || return
    log_file_view "$c" "Log"
}

log_follow() {
    local c f
    c=$(UI_NOTAGS=1 ui_menu "Follow live" "New lines appear as they happen. Ctrl+C returns here." \
        system "Everything - the whole system journal" \
        auth   "Logins - SSH logins only" \
        file   "A log file - choose one from /var/log") || return
    case $c in
        file) log_pick_file_path f || return ;;
    esac
    [[ $UI != plain ]] && clear
    echo "Following live - press Ctrl+C to stop."
    echo
    trap 'true' INT
    case $c in
        system) if has_journal; then journalctl -f -n 20; else tail -n 20 -F "$(first_file /var/log/syslog /var/log/messages)"; fi ;;
        auth)   if has_journal; then journalctl -f -n 20 -t sshd -t sshd-session; else tail -n 20 -F "$(first_file /var/log/auth.log /var/log/secure)"; fi ;;
        file)   tail -n 20 -F "$f" ;;
    esac
    trap - INT
}

log_pick_file_path() { # varname
    local items=() p c
    while read -r p; do items+=("$p" ""); done < <(find /var/log -type f -name '*.log' -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -n 30 | cut -d' ' -f2-)
    (( ${#items[@]} )) || { ui_msg "Follow" "No log files found."; return 1; }
    c=$(ui_menu "Follow a file" "Choose a log file:" "${items[@]}") || return 1
    printf -v "$1" '%s' "$c"
}
