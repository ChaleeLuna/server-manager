# shellcheck shell=bash
# =============================================================================
#  30-security/firewall.sh - UFW firewall and blocking IP addresses
#
#  Safety: before the firewall is turned on, the SSH port(s) are allowed, so
#  the admin cannot lock themselves out. Blocking the admin's own IP is refused.
# =============================================================================

ufw_require() {
    if ufw_installed; then return 0; fi
    if [[ $(pkg_mgr) != apt ]]; then
        ui_msg "Firewall" "UFW is not available here. RHEL/Rocky/Alma use firewalld:
  firewall-cmd --list-all"; return 1
    fi
    ui_yesno "Firewall" "UFW (Uncomplicated Firewall) is not installed. Install it now?
It stays OFF until you turn it on." || return 1
    run_visible "Installing UFW" env DEBIAN_FRONTEND=noninteractive apt-get install -y ufw
    ufw_installed
}

firewall_menu() {
    in_container && { ui_msg "Firewall" "This runs in a container - the firewall is managed on the host."; return; }
    ufw_require || return
    local c state
    while :; do
        if ufw_active; then state="ON"; else state="OFF - everything is reachable"; fi
        c=$(UI_NOTAGS=1 ui_menu "Firewall (UFW)" "Firewall: $state
Incoming connections are blocked unless a rule allows them." \
            status  "Show rules - what is allowed or closed now (only shows)" \
            on      "Turn firewall ON - SSH is allowed first, so you stay in" \
            allow   "Allow a port - open one to the internet (e.g. web 80/443)" \
            deny    "Close a port - block it from the internet" \
            delete  "Delete a rule - remove one allow / close rule" \
            off     "Turn firewall OFF - every port open again (asks first)" \
            help    "Help - how the firewall works") || return
        case $c in
            status) firewall_status ;;
            on)     firewall_enable ;;
            allow)  firewall_port allow ;;
            deny)   firewall_port deny ;;
            delete) firewall_delete_rule ;;
            off)    ufw_active && ui_yesno "Firewall" "Turn the firewall OFF? Every listening port becomes reachable." \
                        && run ufw disable && ui_msg "Firewall" "Firewall is OFF." ;;
            help)   firewall_help ;;
        esac
    done
}

firewall_status() {
    {
        ufw status verbose 2>&1 | head -n 6
        echo
        if ufw_active; then
            echo "RULES"
            ufw status numbered 2>/dev/null | grep '^\[' | sed 's/^/  /' | or_none "No rules."
        else
            echo "The firewall is OFF - rules below are saved but not used:"
            ufw show added 2>/dev/null | tail -n +2 | sed 's/^/  /' | or_none "No rules."
        fi
    } | ui_text "Firewall rules"
}

firewall_enable() {
    ufw_active && { ui_msg "Firewall" "The firewall is already ON."; return; }
    local p items=() sel proto port scope prog sp
    sp=" $(ssh_ports | tr '\n' ' ') "
    # offer every public listening port; SSH + web are ticked
    while read -r proto port scope prog; do
        [[ $scope == public ]] || continue
        [[ $sp == *" $port "* ]] && continue
        items+=("$port/$proto" "$prog $(port_name "$port" "$proto")" "$([[ $port =~ ^(80|443)$ ]] && echo ON || echo OFF)")
    done < <(listening_ports)
    if (( ${#items[@]} )); then
        sel=$(ui_checklist "Firewall: allow ports" "SSH ($(echo $sp)) is always allowed.
Which other open ports should stay reachable from the internet?" "${items[@]}") || return
    fi
    ui_yesno "Turn firewall ON" "This will:
 - block all incoming connections by default
 - allow SSH on port(s):$sp(so you stay connected)
 - allow: ${sel:-nothing else}
Outgoing connections stay allowed.

Turn the firewall ON?" || return
    run ufw default deny incoming && run ufw default allow outgoing || return
    for p in $(ssh_ports); do run ufw allow "$p/tcp" comment 'SSH' || return; done
    for p in $sel; do run ufw allow "$p"; done
    run ufw --force enable && ui_msg "Firewall" "Firewall is ON. SSH and the chosen ports are allowed."
}

firewall_port() { # allow|deny
    local action="$1" c port from="" more=() pr n scope prog mine
    while read -r pr n scope prog; do
        [[ $scope == public && $n/$pr != 80/tcp && $n/$pr != 443/tcp ]] && more+=("$n/$pr" "In use now - port $n/$pr, $prog")
    done < <(listening_ports | head -n 30)
    c=$(UI_NOTAGS=1 ui_menu "Firewall: $action" "Which port?" \
        80/tcp   "Web (HTTP) - port 80/tcp" \
        443/tcp  "Secure web (HTTPS) - port 443/tcp" \
        "${more[@]}" \
        custom   "Other port - type one or a range (3000/tcp, 8000:8100/tcp)") || return
    if [[ $c == custom ]]; then
        port=$(ui_input "Firewall: $action" "Port, optionally /tcp or /udp. Range: 8000:8100/tcp") || return
    else
        port=$c
    fi
    [[ $port =~ ^[0-9]{1,5}(:[0-9]{1,5})?(/(tcp|udp))?$ ]] || { ui_msg "Firewall" "Invalid port '$port'."; return; }
    if [[ $action == deny && " $(ssh_ports | tr '\n' ' ') " == *" ${port%%/*} "* ]]; then
        ui_yesno "Warning" "Port ${port%%/*} is your SSH port. Closing it locks you out. Continue?" || return
    fi
    if [[ $action == allow ]]; then
        mine=$(admin_ip); more=(everywhere "the whole internet")
        valid_ip "$mine" && more+=("$mine" "only the address you are connected from")
        from=$(choose "Firewall: allow $port" "Allow from everywhere, or only from one IP / network?" "" \
            "IP or network, e.g. 203.0.113.10 or 10.0.0.0/24 (empty = everywhere):" "${more[@]}") || return
        [[ $from == everywhere ]] && from=""
        [[ -n $from ]] && ! valid_ip "$from" && { ui_msg "Firewall" "Invalid IP '$from'."; return; }
    fi
    if [[ -n $from ]]; then
        local p="${port%%/*}" pr="${port#*/}"; [[ $pr == "$port" ]] && pr=""
        run ufw allow from "$from" to any port "$p" ${pr:+proto "$pr"} || return
    else
        run ufw "$action" "$port" || return
    fi
    ui_msg "Firewall" "Rule added: $action $port${from:+ from $from}.$(ufw_active || echo "
Note: the firewall is OFF - turn it on to use the rules.")"
}

firewall_delete_rule() {
    ufw_active || { ui_msg "Firewall" "Rules can be deleted while the firewall is ON. (It is OFF.)"; return; }
    local items=() n rule c
    while IFS= read -r line; do
        n=$(sed 's/^\[ *\([0-9]*\)\].*/\1/' <<<"$line"); rule=$(sed 's/^\[ *[0-9]*\] *//' <<<"$line")
        items+=("$n" "$rule")
    done < <(ufw status numbered 2>/dev/null | grep '^\[')
    (( ${#items[@]} )) || { ui_msg "Firewall" "There are no rules to delete."; return; }
    c=$(ui_menu "Delete rule" "Choose the rule to delete:" "${items[@]}") || return
    rule=$(ufw status numbered | grep "^\[ *$c\]")
    local p
    for p in $(ssh_ports); do
        [[ $rule =~ (^|[^0-9])$p(/tcp)?[[:space:]] && $rule == *ALLOW* ]] \
            && ! ui_yesno "Warning" "This rule allows SSH (port $p). Deleting it can lock you out. Continue?" && return
    done
    ui_yesno "Delete rule" "Delete: $rule ?" || return
    run ufw --force delete "$c" && ui_msg "Firewall" "Rule deleted."
}

# --- block IP -----------------------------------------------------------------------------
blockip_menu() {
    in_container && { ui_msg "Block IP" "This runs in a container - block IPs on the host."; return; }
    ufw_require || return
    local c n
    while :; do
        n=$(blocked_ips | wc -l)
        c=$(UI_NOTAGS=1 ui_menu "Block IP addresses" "Blocked: $n   Firewall: $(ufw_active && echo ON || echo "OFF (blocks do nothing until it is on)")
A blocked IP cannot connect to ANY port of this server." \
            block   "Block an IP address - or a whole network (e.g. 1.2.3.0/24)" \
            unblock "Unblock an IP - let one connect again ($n blocked)" \
            list    "List blocked IPs - every blocked address (only shows)") || return
        case $c in
            block)    block_ip ;;
            unblock)  unblock_ip ;;
            list)     blocked_ips | sed 's/^/  /' | or_none "No IP is blocked." | ui_text "Blocked IPs" ;;
        esac
    done
}

blocked_ips() {
    { ufw status 2>/dev/null | awk '$2 == "DENY" && $3 == "IN" && $1 == "Anywhere" {print $4}'
      ufw show added 2>/dev/null | awk '$2 == "deny" && $3 == "from" && !/ port / {print $4}'; } | sort -u
}

block_ip() {
    local ip mine
    # shellcheck disable=SC2046
    ip=$(choose_ip "Block IP" "IP address or network to block. Examples:
  203.0.113.50        one address
  203.0.113.0/24      a whole network" "$(admin_ip)" $(blocked_ips)) || return
    valid_ip "$ip" || { ui_msg "Block IP" "Invalid IP '$ip'."; return; }
    mine=$(admin_ip)
    if [[ -n $mine && ( $ip == "$mine" || $ip == "$mine/32" ) ]]; then
        ui_msg "Not allowed" "$ip is the address YOU are connected from. Blocking it would lock you out."; return
    fi
    if [[ $ip == */* && -n $mine ]] && python3 -c "import ipaddress,sys; sys.exit(0 if ipaddress.ip_address('$mine') in ipaddress.ip_network('$ip', strict=False) else 1)" 2>/dev/null; then
        ui_msg "Not allowed" "Your own address ($mine) is inside $ip. Blocking it would lock you out."; return
    fi
    run ufw insert 1 deny from "$ip" comment 'blocked by server-manager' || return
    ss -K dst "${ip%/*}" >/dev/null 2>&1        # drop open connections from it
    ui_msg "Block IP" "$ip is blocked.$(ufw_active || echo "
Note: the firewall is OFF - turn it on (Security > Firewall) for the block to work.")"
}

unblock_ip() {
    local items=() ip c
    while read -r ip; do [[ -n $ip ]] && items+=("$ip" "blocked"); done < <(blocked_ips)
    (( ${#items[@]} )) || { ui_msg "Unblock IP" "No IP is blocked."; return; }
    c=$(ui_menu "Unblock IP" "Choose the address to unblock:" "${items[@]}") || return
    run ufw delete deny from "$c" && ui_msg "Unblock IP" "$c is unblocked."
}

firewall_help() {
    ui_text "Help: Firewall" <<'EOF'
WHAT A FIREWALL DOES
  Programs listen on ports (SSH 22, web 80/443, MySQL 3306 ...).
  Without a firewall every port is reachable from the internet. With
  UFW on, incoming connections are blocked unless a rule allows them.

GOOD SETUP
  Allow:  SSH (your port), 80 and 443 if this is a web server.
  Everything else (databases, admin panels) stays closed, or is
  allowed only from your office IP.

SAFETY IN THIS TOOL
  - Turning the firewall on always allows SSH first.
  - Deleting or closing the SSH rule asks for confirmation.
  - Blocking your own IP is refused.

BLOCK IP vs FAIL2BAN
  Block IP   permanent, you decide (e.g. an attacker you found
             in the logs).
  fail2ban   automatic and temporary: bans IPs that fail to log in
             too many times.
EOF
}
