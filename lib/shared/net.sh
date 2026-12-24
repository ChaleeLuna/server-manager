# shellcheck shell=bash
# =============================================================================
#  shared/net.sh - network helpers: IPs, listening ports, firewall and fail2ban state
# =============================================================================

# IP the admin is connected from (never block it)
admin_ip() {
    local ip="${SSH_CLIENT%% *}"
    [[ -z $ip ]] && ip=$(who -m 2>/dev/null | sed -n 's/.*(\(.*\)).*/\1/p')
    [[ -z $ip ]] && ip=$(who | awk -v u="$ADMIN" '$1 == u {gsub(/[()]/, "", $NF); print $NF; exit}')
    echo "$ip"
}

valid_ip() { # IPv4 / IPv6, optional /CIDR
    if [[ $1 =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})(/([0-9]|[12][0-9]|3[0-2]))?$ ]]; then
        local o; for o in "${BASH_REMATCH[@]:1:4}"; do (( 10#$o <= 255 )) || return 1; done
        return 0
    fi
    [[ $1 =~ ^[0-9a-fA-F:]+:[0-9a-fA-F:]*(/[0-9]{1,3})?$ ]]
}

ufw_installed() { command -v ufw >/dev/null; }

ufw_active()    { ufw_installed && ufw status 2>/dev/null | grep -q '^Status: active'; }

f2b_installed() { command -v fail2ban-client >/dev/null; }

f2b_running()   { f2b_installed && fail2ban-client ping >/dev/null 2>&1; }

f2b_jails()     { fail2ban-client status 2>/dev/null | sed -n 's/.*Jail list:[[:space:]]*//p' | tr ',' '\n' | tr -d ' ' | grep -v '^$'; }

f2b_banned()    { fail2ban-client status "$1" 2>/dev/null | sed -n 's/.*Banned IP list:[[:space:]]*//p' | tr ' ' '\n' | grep -v '^$'; }

main_iface() { ip route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i + 1); exit}}'; }

# "proto port scope program" for every listening socket (deduplicated)
listening_ports() {
    ss -H -tulpn 2>/dev/null | awk '{
        proto = $1; addr = $5; n = split(addr, a, ":"); port = a[n]
        host = substr(addr, 1, length(addr) - length(port) - 1)
        scope = (host ~ /^(127\.|\[?::1\]?|localhost)/ || host ~ /%lo$/) ? "local" : "public"
        prog = "-"; if (match($0, /\("[^"]+"/)) prog = substr($0, RSTART + 2, RLENGTH - 3)
        key = proto ":" port ":" scope
        if (!(key in seen)) { seen[key] = 1; print proto, port, scope, prog }
    }' | sort -k3,3r -k2,2n
}

port_name() { getent services "$1/$2" 2>/dev/null | awk '{print $1}'; }

firewall_state_for() { # proto port -> allowed / blocked / no firewall
    if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q '^Status: active'; then
        if ufw status 2>/dev/null | awk -v p="$2" -v pr="$1" '$1 == p || $1 == p "/" pr || $1 ~ "^" p "/" {if ($2 ~ /ALLOW/) f = 1} END {exit !f}'; then
            echo "allowed"
        else
            echo "BLOCKED by UFW"
        fi
    else
        echo "open (no firewall)"
    fi
}

public_ip() { # needs internet; empty when offline
    command -v curl >/dev/null || return
    curl -4 -fsS --max-time 5 https://api.ipify.org 2>/dev/null || curl -4 -fsS --max-time 5 https://ifconfig.me 2>/dev/null
}
