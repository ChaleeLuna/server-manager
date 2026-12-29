# shellcheck shell=bash
# =============================================================================
#  10-monitor/dashboard.sh - full-screen overview on a black terminal screen:
#  resources, network, open ports, security, updates, services, logged-in users
#  (also used, without colours, for the daily Telegram report)
# =============================================================================

# ---- facts (slow ones are cached) -----------------------------------------------------
# the address of every failed SSH login in the last 24 h, one line per try
_ssh_fail_from() {
    {
        if has_journal; then journalctl -q --no-pager -S -24h -t sshd -t sshd-session 2>/dev/null
        else
            # auth.log has no year: keep lines of today and yesterday
            local f; f=$(first_file /var/log/auth.log /var/log/secure) || return
            grep -E "^($(date '+%b %e')|$(date -d yesterday '+%b %e')) " "$f" 2>/dev/null
        fi
    } | grep -E 'Failed password|Invalid user|authentication failure' |
        sed -nE 's/.*from ([0-9a-fA-F.:]+).*/\1/p'      # the last "from": a user name can hold one too
}
# "<failed attempts> <distinct IPs>" for SSH in the last 24 h
ssh_fail_stats() { _ssh_fail_from | awk '{n++; ip[$1] = 1} END {c = 0; for (i in ip) c++; print n + 0, c}'; }
# "<failed attempts> <IP>" per address, most first
ssh_fail_ips() { _ssh_fail_from | sort | uniq -c | sort -rn | awk '{print $1, $2}'; }

# "<pending> <security>" updates
updates_stats() { echo "$(pending_updates) $(security_updates_count)"; }

# "<password-login> <root-login>" from the effective sshd config (one sshd -T call)
ssh_login_modes() {
    local sshd; sshd=$(command -v sshd || echo /usr/sbin/sshd)
    [[ -x $sshd ]] || { echo "- -"; return; }
    mkdir -p /run/sshd
    "$sshd" -T -C "user=root,host=localhost,addr=127.0.0.1" 2>/dev/null \
        | awk '$1 == "passwordauthentication" {p = $2} $1 == "permitrootlogin" {r = $2}
               END {if (r == "without-password") r = "prohibit-password"; print (p ? p : "-"), (r ? r : "-")}'
}

f2b_banned_total() {
    local j n=0
    for j in $(f2b_jails); do n=$(( n + $(f2b_banned "$j" | wc -l) )); done
    echo "$n"
}

# ---- rendering ---------------------------------------------------------------------------
# dashboard_render <colour 1|0>   (expects sample_usage to have run)
dashboard_render() {
    local color="${1:-1}" B="" D="" G="" Y="" R="" C="" N=""
    if (( color )); then
        B=$'\e[1m' D=$'\e[2m' G=$'\e[32m' Y=$'\e[33m' R=$'\e[31m' C=$'\e[36m' N=$'\e[0m'
    fi
    local issues=() warns=()
    _pc() { # colour for a percentage (warn, crit)
        if (( $1 >= $3 )); then printf '%s' "$R"; elif (( $1 >= $2 )); then printf '%s' "$Y"; else printf '%s' "$G"; fi
    }
    _row() { printf '%s%-9s%s%s\n' "$B" "$1" "$N" "$2"; }

    # --- header
    local up now
    up=$(uptime_short)
    now=$(date '+%a %d %b %H:%M %Z')
    printf '%s%s%s  %s  up %s%s   %s%s%s\n' "$B$C" "$(hostname | cut -c1-24)" "$N" "$(os_name | cut -c1-26)" "$up" "" "$D" "$now" "$N"
    printf '%s%s%s\n' "$D" "$(printf '%*s' 78 '' | tr ' ' '-')" "$N"

    # --- resources
    local c l1 l5 l15 ram avail used pct swap sfree
    c=$(cores); read -r l1 l5 l15 _ </proc/loadavg
    _row "CPU" "$(_pc "$CPU_PCT" 70 90)$(bar "$CPU_PCT")$N $(printf '%3d%%' "$CPU_PCT")  $c cores  load $l1 $l5 $l15"
    awk -v l="$l15" -v c="$c" 'BEGIN {exit !(l > c * 1.5)}' && issues+=("CPU overloaded: load $l15 on $c cores")

    ram=$(ram_kb); avail=$(avail_kb); used=$(( ram - avail )); pct=$(( used * 100 / ram ))
    _row "RAM" "$(_pc $pct 80 90)$(bar $pct)$N $(printf '%3d%%' $pct)  $(human_kb $used) / $(human_kb "$ram")  ($(human_kb "$avail") free)"
    (( avail * 10 < ram )) && issues+=("RAM almost full: only $(human_kb "$avail") free")

    swap=$(swap_kb); sfree=$(swapfree_kb)
    if (( swap > 0 )); then
        pct=$(( (swap - sfree) * 100 / swap ))
        _row "SWAP" "$(_pc $pct 50 80)$(bar $pct)$N $(printf '%3d%%' $pct)  $(human_kb $(( swap - sfree ))) / $(human_kb "$swap")"
        (( pct >= 80 )) && warns+=("Swap ${pct}% used")
    else
        _row "SWAP" "${D}none$N"
    fi
    local m s u p
    while read -r m s u p; do
        p=${p%\%}
        _row "DISK" "$(_pc "$p" 80 90)$(bar "$p")$N $(printf '%3d%%' "$p")  $(human_kb "$u") / $(human_kb "$s")  $m"
        (( p >= 90 )) && issues+=("Disk $m ${p}% full")
        (( p >= 80 && p < 90 )) && warns+=("Disk $m ${p}% full")
    done < <(df -Pk -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs 2>/dev/null | awk 'NR > 1 {print $6, $2, $3, $5}' | head -n 4)

    # --- network
    local ifc pub
    ifc=$(main_iface); pub=$(cached publicip 3600 public_ip)
    _row "NETWORK" "${ifc:-?} $(hostname -I 2>/dev/null | awk '{print $1}')  public ${pub:-?}  in $(human_rate "$NET_RX_RATE") out $(human_rate "$NET_TX_RATE")"

    # --- open ports (public) with firewall state
    local fw_on=0 ufwst="" line="" items=() proto port scope prog st loc=0 item="" w=0
    ufw_active && { fw_on=1; ufwst=$(ufw status 2>/dev/null); }
    while read -r proto port scope prog; do
        [[ $scope == local ]] && { (( loc++ )); continue; }
        [[ $proto == udp* && $port == 68 ]] && continue      # DHCP client
        if (( fw_on )); then
            if awk -v p="$port" -v pr="${proto%6}" '$1 == p || $1 == p "/" pr {if ($2 ~ /ALLOW/) f = 1} END {exit !f}' <<<"$ufwst"
            then st="$G"; else st="$D"; fi
        else
            st="$Y"
        fi
        items+=("$st$port/${proto%6} ${prog:0:10}$N")
    done < <(listening_ports)
    if (( ${#items[@]} )); then
        local plines=() pad first=1
        for item in "${items[@]}"; do
            if (( w + 22 > 66 )) && [[ -n $line ]]; then plines+=("$line"); line=""; w=0; fi
            pad=$(( 22 - $(_vislen "$item") )); (( pad < 1 )) && pad=1
            line+="$item$(printf '%*s' "$pad" '')"; w=$(( w + 22 ))
        done
        plines+=("$line")
        for line in "${plines[@]}"; do _row "$( (( first )) && echo PORTS)" "$line"; first=0; done
    else
        _row "PORTS" "${D}nothing reachable from outside$N"
    fi
    if (( color )); then
        _row "" "${D}$loc local-only  ($( (( fw_on )) && echo "green = allowed by firewall, grey = blocked" || echo "yellow = open, no firewall"))$N"
    else
        _row "" "$loc local-only$( (( fw_on )) || echo "  (no firewall: all of these are open)")"
    fi

    # --- security
    local f2b="" pw root fails ips
    if f2b_running; then f2b="${G}fail2ban ON$N ($(f2b_banned_total) banned)"
    elif f2b_installed; then f2b="${Y}fail2ban stopped$N"; issues+=("fail2ban is installed but not running")
    else f2b="${Y}fail2ban off$N"; fi
    read -r pw root < <(cached sshmodes 300 ssh_login_modes)
    [[ $root == prohibit-password ]] && root="key only"
    _row "SECURITY" "$( (( fw_on )) && echo "${G}Firewall ON$N" || echo "${R}Firewall OFF$N")   $f2b   SSH passwords: $( [[ $pw == no ]] && echo "${G}off$N" || echo "${Y}$pw$N")  root: $( [[ $root == no ]] && echo "${G}no$N" || echo "$root")"
    (( fw_on )) || warns+=("Firewall is off")
    read -r fails ips < <(cached sshfails 300 ssh_fail_stats)
    _row "LOGINS" "$( (( ${fails:-0} > 100 )) && echo "$Y" )${fails:-0} failed SSH logins in 24 h$N from ${ips:-0} IPs  ${D}(Log Viewer > Logins)$N"

    # --- updates
    local pend sec reboot=""
    read -r pend sec < <(cached updates 1800 updates_stats)
    [[ -f /var/run/reboot-required ]] && { reboot="   ${R}REBOOT NEEDED$N"; warns+=("Reboot needed to finish updates"); }
    _row "UPDATES" "${pend:-0} waiting, $( (( ${sec:-0} )) && echo "$R${sec} security$N" || echo "${G}0 security$N")   auto security: $(autoupd_enabled && echo "${G}ON$N" || echo "${Y}OFF$N")$reboot"
    (( ${sec:-0} )) && issues+=("$sec security updates waiting")

    # --- services
    if has_systemd; then
        local running failed
        running=$(systemctl list-units --type=service --state=running --no-legend 2>/dev/null | wc -l)
        failed=$(failed_services | xargs)
        _row "SERVICES" "$running running   failed: $( [[ -n $failed ]] && echo "$R$failed$N" || echo "${G}none$N")"
        [[ -n $failed ]] && issues+=("Failed services: $failed")
    fi

    # --- users logged in now
    local wl; wl=$(who 2>/dev/null | awk '{from = "console"; t = "?"
                       if ($NF ~ /^\(/) {from = $NF; gsub(/[()]/, "", from)}
                       for (i = 3; i <= NF; i++) if ($i ~ /^[0-9]?[0-9]:[0-9][0-9]$/) t = $i
                       printf "%-10s %-7s from %-20s since %s\n", substr($1, 1, 10), $2, substr(from, 1, 20), t}')
    if [[ -n $wl ]]; then
        local first=1
        while read -r line; do _row "$( (( first )) && echo USERS)" "$line"; first=0; done < <(head -n 4 <<<"$wl")
        (( $(wc -l <<<"$wl") > 4 )) && _row "" "${D}... $(( $(wc -l <<<"$wl") - 4 )) more$N"
    else
        _row "USERS" "${D}nobody logged in$N"
    fi

    # --- top programs
    _row "TOP CPU" "$(ps -eo pcpu=,comm= --sort=-pcpu | head -n 4 | awk '{printf "%s %s%%   ", $2, $1}')"
    _row "TOP RAM" "$(ps -eo rss=,comm= | awk '{m[$2] += $1} END {for (k in m) print m[k], k}' | sort -rn | head -n 4 \
        | while read -r kb n; do printf '%s %s   ' "$n" "$(human_kb "$kb")"; done)"
    declare -F alerts_status_line >/dev/null && _row "ALERTS" "$(alerts_status_line "$color")"

    # --- what needs attention
    printf '%s%s%s\n' "$D" "$(printf '%*s' 78 '' | tr ' ' '-')" "$N"
    if (( ${#issues[@]} + ${#warns[@]} == 0 )); then
        printf '%sAll good - nothing needs attention.%s\n' "$G" "$N"
    else
        for item in "${issues[@]}"; do printf '%s[!!] %s%s\n' "$R" "$item" "$N"; done
        for item in "${warns[@]}";  do printf '%s[!]  %s%s\n' "$Y" "$item" "$N"; done
    fi
}

# cut lines to <width> visible characters (colour codes do not count)
_clip() {
    awk -v w="$1" '{
        out = ""; n = 0; s = $0
        while (length(s) > 0) {
            if (match(s, /^\033\[[0-9;]*m/)) { out = out substr(s, 1, RLENGTH); s = substr(s, RLENGTH + 1); continue }
            if (n < w) { out = out substr(s, 1, 1); n++ }
            s = substr(s, 2)
        }
        print out "\033[0m" }'
}
_term_cols() { local c; c=$(stty size </dev/tty 2>/dev/null | cut -d' ' -f2); echo "${c:-80}"; }

_vislen() { local s; s=$(sed 's/\x1b\[[0-9;]*m//g' <<<"$1"); echo "${#s}"; }

# ---- screens -----------------------------------------------------------------------------
_term_rows() { local r; r=$(stty size </dev/tty 2>/dev/null | cut -d' ' -f1); echo "${r:-24}"; }

# r = refresh, l = live (refresh every 3 s until a key is pressed), other key = back
overview_page() {
    local out key rows live=0
    clear; printf '\n  Reading the server (1 second)...'
    while :; do
        sample_usage
        out=$(dashboard_render 1 | _clip $(( $(_term_cols) - 1 )))
        rows=$(_term_rows)
        if (( ! live && $(wc -l <<<"$out") + 1 > rows )) && command -v less >/dev/null; then
            clear; printf '%s\n' "$out" | less -R -S -P ' Arrows = scroll   q = back ' 2>/dev/null
            break
        fi
        printf '\e[H\e[2J%s\n' "$(head -n $(( rows - 1 )) <<<"$out")"
        if (( live )); then
            printf '\e[2m LIVE - refreshes every 3 s   any key = stop\e[0m'
            read -rsn1 -t 2 key </dev/tty && live=0
            continue
        fi
        printf '\e[2m r = refresh   l = live   any other key = back\e[0m'
        read -rsn1 key </dev/tty || break
        case $key in
            [rR]) printf '\r\e[2m refreshing...\e[0m\e[K' ;;
            [lL]) live=1 ;;
            *)    break ;;
        esac
    done
    UI_DIRTY=1
}

