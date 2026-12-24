# shellcheck shell=bash
# =============================================================================
#  NETWORK - addresses, internet check, DNS, connections, speed test
# =============================================================================

source_module_files "$(dirname "${BASH_SOURCE[0]}")"

network_menu() {
    local c
    while :; do
        c=$(ui_menu "Network" "Interface: $(main_iface)   IP: $(hostname -I 2>/dev/null | awk '{print $1}')   Gateway: $(default_gw)
DNS: $(dns_servers)" \
            info     "Network information - IPs, public IP, routes" \
            speed    "Speed test - download / upload / latency" \
            check    "Internet check - find what is broken" \
            ping     "Ping / trace a host" \
            lookup   "DNS lookup - what IP a domain points to" \
            dns      "DNS servers - change / reset" \
            conns    "Network connections - who is connected" \
            help     "Help") || return
        case $c in
            info)   network_info ;;
            speed)  speedtest_menu ;;
            check)  internet_check ;;
            ping)   ping_host ;;
            lookup) dns_lookup ;;
            dns)    dns_menu ;;
            conns)  connections_page ;;
            help)   network_help ;;
        esac
    done
}

network_help() {
    ui_text "Help: Network" <<'EOF'
WEBSITE / SERVER NOT REACHABLE? IN THIS ORDER
  1. Internet check   shows which step fails.
  2. Monitor > Open ports   is the program listening, is it public?
  3. Security > Firewall    is the port allowed?
  4. DNS lookup       does the domain point to this server's
                      public IP (Network information)?

WORDS
  Public IP     the address the internet sees.
  Gateway       the router that connects the server to the internet.
  DNS           turns names into IP addresses.
  Latency       how long a reply takes (ms).
EOF
}

register_module "Network" "IP, internet check, DNS, speed test" network_menu
