# shellcheck shell=bash
# =============================================================================
#  30-security/fail2ban.sh - fail2ban: install, status, banned IPs, ban / unban, settings
# =============================================================================

F2B_JAIL="/etc/fail2ban/jail.d/server-manager-sshd.local"

f2b_install() {
    if ! command -v apt-get >/dev/null && ! command -v dnf >/dev/null; then
        ui_msg "fail2ban" "Install fail2ban with your package manager, then run this again."; return
    fi
    [[ $UI != plain ]] && clear
    echo "Installing fail2ban ..."
    if command -v apt-get >/dev/null; then
        DEBIAN_FRONTEND=noninteractive apt-get install -y fail2ban
    else
        dnf install -y fail2ban
    fi
    if ! command -v fail2ban-client >/dev/null; then
        log "FAIL install fail2ban"
        read -rp "Install failed. Press Enter..." _ </dev/tty; return
    fi
    mkdir -p "$(dirname "$F2B_JAIL")"
    cat >"$F2B_JAIL" <<EOF
# Managed by server-manager
[sshd]
enabled  = true
port     = $(ssh_ports | paste -sd, -)
maxretry = 5
findtime = 10m
bantime  = 1h
ignoreip = 127.0.0.1/8 ::1 $(admin_ip)
EOF
    systemctl enable --now fail2ban 2>/dev/null; systemctl restart fail2ban 2>/dev/null
    sleep 2
    log "OK   fail2ban installed + sshd jail"
    echo; fail2ban-client status sshd 2>&1 | head -n 12
    echo; read -rp "Press Enter to continue..." _ </dev/tty
}

fail2ban_menu() {
    if ! f2b_installed; then
        ui_yesno "fail2ban" "fail2ban is not installed.

It watches the logs and bans IP addresses that fail to log in too many
times (e.g. 5 wrong SSH passwords = banned for 1 hour).

Install it now?" && f2b_install
        f2b_installed || return
    fi
    local c total j
    while :; do
        total=0
        for j in $(f2b_jails); do total=$(( total + $(f2b_banned "$j" | wc -l) )); done
        c=$(UI_NOTAGS=1 ui_menu "fail2ban" "Status: $(f2b_running && echo running || echo "NOT running")   Jails: $(f2b_jails | xargs)   Banned now: $total" \
            banned   "Banned IPs ($total) - see who is banned, unban one" \
            unban    "Unban an IP - let one address connect again" \
            unbanme  "Unban my IP - $(admin_ip), the address you use now" \
            ban      "Ban an IP - block one address by hand" \
            settings "Settings - how many tries, how long a ban lasts" \
            restart  "Restart fail2ban - stop and start the service") || return
        case $c in
            banned)   f2b_banned_page ;;
            unban)    f2b_unban ;;
            unbanme)  f2b_unban_ip "$(admin_ip)" ;;
            ban)      f2b_ban ;;
            settings) f2b_settings ;;
            restart)  run systemctl restart fail2ban && ui_msg "fail2ban" "fail2ban restarted." ;;
        esac
    done
}

f2b_banned_page() {
    f2b_running || { ui_msg "fail2ban" "fail2ban is not running."; return; }
    {
        local j any=0
        for j in $(f2b_jails); do
            echo "JAIL: $j"
            fail2ban-client status "$j" 2>/dev/null | grep -E 'Currently|Total' | sed 's/[|`-]//g; s/^ */  /'
            f2b_banned "$j" | sed 's/^/    /' | or_none "(nobody banned)"
            echo
            any=1
        done
        (( any )) || echo "No jails are active."
    } | ui_text "Banned by fail2ban"
}

f2b_unban() {
    local items=() j ip c
    for j in $(f2b_jails); do
        while read -r ip; do [[ -n $ip ]] && items+=("$ip" "jail: $j"); done < <(f2b_banned "$j")
    done
    (( ${#items[@]} )) || { ui_msg "Unban" "Nobody is banned by fail2ban right now."; return; }
    c=$(ui_menu "Unban IP" "Choose the address to unban:" "${items[@]}") || return
    f2b_unban_ip "$c"
}

f2b_unban_ip() {
    [[ -n $1 ]] || { ui_msg "Unban" "Could not find your IP address."; return; }
    if fail2ban-client unban "$1" >/dev/null 2>&1; then
        log "OK   fail2ban unban $1"; ui_msg "Unban" "$1 is unbanned."
    else
        ui_msg "Unban" "$1 was not banned."
    fi
}

f2b_ban() {
    local ip j
    ip=$(choose_ip "Ban IP" "IP address to ban (for the jail's ban time):" "$(admin_ip)" $(for j in $(f2b_jails); do f2b_banned "$j"; done)) || return
    valid_ip "$ip" || { ui_msg "Ban" "Invalid IP '$ip'."; return; }
    [[ $ip == "$(admin_ip)" ]] && { ui_msg "Not allowed" "That is YOUR address."; return; }
    j=$(f2b_jails | head -n1)
    [[ -n $j ]] || { ui_msg "Ban" "No jail is active."; return; }
    run fail2ban-client set "$j" banip "$ip" && ui_msg "Ban" "$ip is banned (jail: $j).
For a permanent block use: Security > Block an IP address."
}

f2b_settings() {
    local cur_r cur_t cur_f r t f
    cur_r=$(sed -n 's/^maxretry *= *//p' "$F2B_JAIL" 2>/dev/null); cur_t=$(sed -n 's/^bantime *= *//p' "$F2B_JAIL" 2>/dev/null)
    cur_f=$(sed -n 's/^findtime *= *//p' "$F2B_JAIL" 2>/dev/null)
    r=$(choose_num "fail2ban settings" "Failed logins allowed before a ban:" "${cur_r:-5}" tries 3 5 10 20) || return
    f=$(choose "fail2ban settings" "...within this time" "${cur_f:-10m}" "...within this time (e.g. 10m, 1h):" \
        5m "5 minutes" 10m "10 minutes" 30m "30 minutes" 1h "1 hour" 1d "1 day") || return
    [[ $cur_t == -1 ]] && cur_t=forever
    t=$(choose "fail2ban settings" "Ban time" "${cur_t:-1h}" "Ban time (e.g. 1h, 1d, 1w, or forever):" \
        10m "10 minutes" 1h "1 hour" 1d "1 day" 1w "1 week" forever "until you unban it") || return
    [[ $t == forever ]] && t=-1
    [[ $r =~ ^[0-9]+$ && $f =~ ^[0-9]+[smhdw]?$ && $t =~ ^(-1|[0-9]+[smhdw]?)$ ]] || { ui_msg "fail2ban" "Invalid value."; return; }
    mkdir -p "$(dirname "$F2B_JAIL")"
    cat >"$F2B_JAIL" <<CONF
# Managed by server-manager
[sshd]
enabled  = true
port     = $(ssh_ports | paste -sd, -)
maxretry = $r
findtime = $f
bantime  = $t
ignoreip = 127.0.0.1/8 ::1 $(admin_ip)
CONF
    if fail2ban-client -t >/dev/null 2>&1; then
        run systemctl restart fail2ban && ui_msg "fail2ban" "Saved: $r failures in $f = banned for $t.
Your current IP ($(admin_ip)) is never banned."
    else
        ui_msg "fail2ban" "Config test failed: $(fail2ban-client -t 2>&1 | tail -n 3)"
    fi
}
