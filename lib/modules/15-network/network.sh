# shellcheck shell=bash
# =============================================================================
#  15-network/network.sh - network info, internet check, DNS, speed test
# =============================================================================

NET_DNS_FILE=/etc/systemd/resolved.conf.d/90-server-manager-dns.conf

default_gw()  { ip route show default 2>/dev/null | awk '/default/ {print $3; f = 1; exit} END {if (!f) print "none"}'; }
dns_servers() {
    if command -v resolvectl >/dev/null && resolvectl dns >/dev/null 2>&1; then
        resolvectl dns 2>/dev/null | sed 's/^.*: *//' | tr ' ' '\n' | grep -v '^$' | sort -u | xargs
    else
        awk '/^nameserver/ {print $2}' /etc/resolv.conf 2>/dev/null | xargs
    fi | awk '{print} END {if (NR == 0) print "none"}' 
}

network_info() {
    ui_info "Network" "Reading network settings..."
    local pub; pub=$(public_ip)
    {
        echo "ADDRESSES"
        printf '  %-16s %s\n' "Public IP" "${pub:-unknown (no internet, or blocked)}"
        printf '  %-16s %s\n' "Gateway" "$(default_gw)"
        printf '  %-16s %s\n' "DNS servers" "$(dns_servers)"
        printf '  %-16s %s\n' "Hostname" "$(hostname -f 2>/dev/null || hostname)"
        echo
        echo "NETWORK CARDS (interfaces)"
        ip -br addr 2>/dev/null | awk '$1 !~ /@NONE$/ && ($2 != "DOWN" || NF > 2) {printf "  %-14s %-8s %s\n", $1, $2, $3 " " $4}'
        echo
        echo "TRAFFIC SINCE BOOT"
        for d in /sys/class/net/*; do
            [[ -d $d/statistics && ${d##*/} != lo ]] || continue
            [[ $(cat "$d/operstate" 2>/dev/null) == down ]] && continue
            printf '  %-12s in %-9s out %s\n' "${d##*/}" "$(human_kb $(( $(cat "$d/statistics/rx_bytes") / 1024 )))" \
                "$(human_kb $(( $(cat "$d/statistics/tx_bytes") / 1024 )))"
        done
        echo
        echo "ROUTES"
        ip route 2>/dev/null | sed 's/^/  /'
        echo
        echo "Public IP = the address the internet sees. If it differs from the"
        echo "addresses above, the server is behind NAT (normal at many hosts)."
    } | ui_text "Network information"
}

# Step by step: card -> gateway -> internet -> DNS. Tells which step fails.
internet_check() {
    local gw
    gw=$(default_gw)
    ui_info "Internet check" "Testing the connection step by step..."
    {
        _step() { # label command...
            local label="$1"; shift
            if "$@" >/dev/null 2>&1; then printf '  [ok]  %s\n' "$label"; else printf '  [!!]  %s\n' "$label"; fi
        }
        echo "STEPS"
        _step "Network card up (has an address)"   bash -c "ip -4 -br addr | grep -qv '^lo'"
        _step "Router / gateway answers (${gw:-none})" ping -c 2 -W 2 "${gw:-0.0.0.0}"
        _step "Internet by IP (1.1.1.1)"            ping -c 2 -W 2 1.1.1.1
        _step "DNS works (names -> IP)"             getent hosts cloudflare.com
        _step "HTTPS works (web)"                   curl -fsS --max-time 6 -o /dev/null https://www.cloudflare.com
        echo
        echo "WHAT A FAILED STEP MEANS"
        echo "  Gateway fails   - cable / network setup / hosting problem."
        echo "  1.1.1.1 fails   - no internet, or the firewall blocks outgoing."
        echo "  DNS fails       - DNS servers wrong: Network > DNS servers."
        echo "  Note: some hosts block ping - then only the DNS / HTTPS steps count."
    } | ui_text "Internet check"
}

ping_host() {
    local h
    h=$(ui_input "Ping / trace" "Host name or IP to test (e.g. google.com):" "") || return
    [[ $h =~ ^[A-Za-z0-9.:-]+$ ]] || { ui_msg "Ping" "Invalid host name."; return; }
    ui_info "Ping" "Pinging $h ..."
    {
        echo "PING (5 packets)"
        ping -c 5 -W 2 "$h" 2>&1 | sed 's/^/  /'
        echo
        if command -v tracepath >/dev/null; then
            echo "ROUTE (each line = one router on the way)"
            timeout 30 tracepath -n -m 20 "$h" 2>&1 | sed 's/^/  /'
        elif command -v traceroute >/dev/null; then
            echo "ROUTE (each line = one router on the way)"
            timeout 30 traceroute -n -m 20 "$h" 2>&1 | sed 's/^/  /'
        fi
    } | ui_text "Ping $h"
}

dns_lookup() {
    local h
    h=$(ui_input "DNS lookup" "Domain to look up (e.g. example.com):" "") || return
    [[ $h =~ ^[A-Za-z0-9.-]+$ ]] || { ui_msg "DNS lookup" "Invalid domain."; return; }
    {
        echo "ADDRESSES OF $h (as this server sees it)"
        getent ahosts "$h" 2>/dev/null | awk '{print $1}' | sort -u | sed 's/^/  /' | or_none "not found"
        if command -v dig >/dev/null; then
            for t in MX NS TXT; do
                echo; echo "$t records"
                dig +short "$h" "$t" 2>/dev/null | sed 's/^/  /' | or_none "none"
            done
        fi
        echo
        echo "Asked DNS servers: $(dns_servers)"
    } | ui_text "DNS lookup"
}

dns_menu() {
    local c dns
    if ! systemctl is-active systemd-resolved >/dev/null 2>&1; then
        ui_msg "DNS servers" "Now: $(dns_servers)

This server does not use systemd-resolved, so this tool cannot change DNS
safely. Change it in your network config (/etc/netplan/*.yaml, or
/etc/resolv.conf) or in your hosting panel."; return
    fi
    c=$(UI_NOTAGS=1 ui_menu "DNS servers" "Now: $(dns_servers)
DNS turns names (google.com) into IP addresses. Your host's DNS is usually
fine - change it only if lookups are slow or fail." \
        cloudflare "Cloudflare - 1.1.1.1 and 1.0.0.1 (fast, private)" \
        google     "Google - 8.8.8.8 and 8.8.4.4" \
        quad9      "Quad9 - 9.9.9.9 (blocks known bad sites)" \
        custom     "My own - type the DNS server addresses myself" \
        default    "Default - go back to the DNS the network / host gives") || return
    case $c in
        cloudflare) dns="1.1.1.1 1.0.0.1" ;;
        google)     dns="8.8.8.8 8.8.4.4" ;;
        quad9)      dns="9.9.9.9 149.112.112.112" ;;
        custom)     dns=$(ui_input "DNS servers" "IP addresses, separated by spaces:" "") || return
                    local i; for i in $dns; do valid_ip "$i" || { ui_msg "DNS" "Invalid IP: $i"; return; }; done ;;
        default)    dns="" ;;
    esac
    local backup=""; [[ -f $NET_DNS_FILE ]] && backup=$(cat "$NET_DNS_FILE")
    if [[ -n $dns ]]; then
        mkdir -p "${NET_DNS_FILE%/*}"
        printf '# Managed by server-manager (Network > DNS servers)\n[Resolve]\nDNS=%s\n' "$dns" >"$NET_DNS_FILE"
    else
        rm -f "$NET_DNS_FILE"
    fi
    systemctl restart systemd-resolved; sleep 2
    if ! getent hosts cloudflare.com >/dev/null 2>&1; then
        if [[ -n $backup ]]; then printf '%s\n' "$backup" >"$NET_DNS_FILE"; else rm -f "$NET_DNS_FILE"; fi
        systemctl restart systemd-resolved
        ui_msg "DNS servers" "Name lookups stopped working with ${dns:-the default} - the old setting was put back."; return
    fi
    log "dns servers: ${dns:-default}"
    ui_msg "DNS servers" "Done. DNS servers now: $(dns_servers)"
}

# ---- speed test ---------------------------------------------------------------
_mbps() { awk -v b="$1" 'BEGIN {printf "%.1f", b * 8 / 1000000}'; }

speedtest_menu() {
    local c
    c=$(UI_NOTAGS=1 ui_menu "Speed test" "Measures this SERVER's internet speed (not your own computer's).
A test uses data: quick ~35 MB, full ~100-500 MB." \
        quick "Quick test - Cloudflare, about 35 MB, nothing to install" \
        full  "Full test - speedtest.net, installs speedtest-cli if needed" \
        help  "Help - what the numbers mean") || return
    case $c in
        quick) speedtest_quick ;;
        full)  speedtest_full ;;
        help)  speedtest_help ;;
    esac
}

speedtest_quick() {
    command -v curl >/dev/null || { ui_msg "Speed test" "curl is not installed (apt install curl)."; return; }
    local url=https://speed.cloudflare.com ping_ms down up i t sum=0 n=0
    ui_info "Speed test" "1/3 Measuring latency..."
    for i in 1 2 3 4 5; do
        t=$(curl -fsS -o /dev/null --max-time 5 -w '%{time_connect}' "$url/__down?bytes=0" 2>/dev/null) || continue
        sum=$(awk -v a="$sum" -v b="$t" 'BEGIN {print a + b}'); (( n++ ))
    done
    (( n )) || { ui_msg "Speed test" "Cannot reach speed.cloudflare.com - check Network > Internet check."; return; }
    ping_ms=$(awk -v s="$sum" -v n="$n" 'BEGIN {printf "%.0f", s / n * 1000}')
    ui_info "Speed test" "2/3 Measuring download (25 MB)..."
    down=$(curl -fsS -o /dev/null --max-time 60 -w '%{speed_download}' "$url/__down?bytes=25000000" 2>/dev/null)
    ui_info "Speed test" "3/3 Measuring upload (10 MB)..."
    up=$(head -c 10000000 /dev/zero | curl -fsS -o /dev/null --max-time 60 -w '%{speed_upload}' \
            -X POST --data-binary @- "$url/__up" 2>/dev/null)
    log "speedtest quick: ping ${ping_ms}ms down $(_mbps "${down:-0}") up $(_mbps "${up:-0}") Mbit/s"
    ui_msg "Speed test (quick)" "Server: Cloudflare (nearest location)

  Latency    $ping_ms ms
  Download   $(_mbps "${down:-0}") Mbit/s
  Upload     $(_mbps "${up:-0}") Mbit/s

One connection only - a fast server line may show less than it can do.
For a fuller result use the Full test."
}

speedtest_full() {
    local cmd out
    if command -v speedtest >/dev/null && speedtest --version 2>/dev/null | grep -qi ookla; then
        cmd=(speedtest --accept-license --accept-gdpr)
    elif command -v speedtest-cli >/dev/null; then
        cmd=(speedtest-cli --secure --simple)
    else
        ui_yesno "Speed test" "speedtest-cli is not installed. Install it now (small, from the
official package sources)?" || return
        case $(pkg_mgr) in
            apt) run_visible "Installing speedtest-cli" env DEBIAN_FRONTEND=noninteractive apt-get install -y speedtest-cli ;;
            dnf) run_visible "Installing speedtest-cli" dnf install -y speedtest-cli ;;
        esac
        command -v speedtest-cli >/dev/null || { ui_msg "Speed test" "Could not install speedtest-cli. Use the Quick test."; return; }
        cmd=(speedtest-cli --secure --simple)
    fi
    ui_info "Speed test" "Running ${cmd[0]} - takes about 30 seconds..."
    if ! out=$(timeout 120 "${cmd[@]}" 2>&1); then
        ui_msg "Speed test" "The test failed:
$(tail -n 5 <<<"$out")
Try the Quick test."; return
    fi
    log "speedtest full: $(tr '\n' ' ' <<<"$out" | cut -c1-200)"
    ui_text "Speed test (full)" <<<"$out"
}

speedtest_help() {
    ui_text "Help: Speed test" <<'EOF'
LATENCY (ms)   time for a reply. Under 20 ms = server is close to
               the test point; 100+ ms = far away or busy line.
DOWNLOAD       how fast the server receives (installs, backups in).
UPLOAD         how fast the server sends - this is what your
               website visitors feel.

Mbit/s vs MB/s: 100 Mbit/s = about 12 MB/s.

Results change with time of day and the test location. Run it a
few times. Much less than your hosting plan promises? Send the
result to your host.
EOF
}

connections_page() {
    local total
    total=$(ss -H -tn state established 2>/dev/null | wc -l)
    {
        echo "Established TCP connections: $total"
        echo
        if (( total == 0 )); then
            echo "  No connections right now."
        else
            echo "BY REMOTE ADDRESS (top 15)"
            {
                printf 'REMOTE IP\tCONNECTIONS\tTO LOCAL PORT(S)\n'
                ss -H -tn state established 2>/dev/null | awk '{
                    n = split($3, l, ":"); lp = l[n]
                    r = $4; m = split(r, a, ":"); ip = substr(r, 1, length(r) - length(a[m]) - 1); gsub(/^\[|\]$/, "", ip)
                    c[ip]++; if (index(ports[ip], " " lp " ") == 0) ports[ip] = ports[ip] " " lp " "
                } END {for (ip in c) {p = ports[ip]; gsub(/  +/, ",", p); gsub(/^ |,? $/, "", p); print c[ip] "\t" ip "\t" p}}' \
                    | sort -rn | head -n 15 | awk -F'\t' '{print $2 "\t" $1 "\t" $3}'
            } | table 3 | sed 's/^/  /'
            echo
            echo "BY LOCAL PORT"
            ss -H -tn state established 2>/dev/null | awk '{n = split($3, l, ":"); c[l[n]]++} END {for (p in c) print c[p], p}' \
                | sort -rn | head -n 10 | while read -r n p; do printf '  %-6s %4s connection(s)  %s\n' "$p" "$n" "$(port_name "$p" tcp)"; done
            echo
            echo "Many connections from one IP you do not know? Block it in"
            echo "Security > Block an IP address."
        fi
    } | ui_text "Network connections"
}
