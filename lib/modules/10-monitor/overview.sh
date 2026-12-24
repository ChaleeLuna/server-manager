# shellcheck shell=bash
# =============================================================================
#  10-monitor/overview.sh - CPU / network sampling, open ports page
# =============================================================================

# --- measurements ------------------------------------------------------------------
_cpu_ticks() { awk '/^cpu / {idle = $5 + $6; total = 0; for (i = 2; i <= NF; i++) total += $i; print total, idle}' /proc/stat; }
_net_bytes() { local i="$1"; [[ -n $i ]] || { echo "0 0"; return; }
               echo "$(cat "/sys/class/net/$i/statistics/rx_bytes" 2>/dev/null || echo 0) $(cat "/sys/class/net/$i/statistics/tx_bytes" 2>/dev/null || echo 0)"; }

# Samples CPU and network for 1 second. Sets CPU_PCT, NET_RX_RATE, NET_TX_RATE (bytes/s)
sample_usage() {
    local t1 i1 t2 i2 r1 x1 r2 x2 ifc
    ifc=$(main_iface)
    read -r t1 i1 < <(_cpu_ticks); read -r r1 x1 < <(_net_bytes "$ifc")
    sleep 1
    read -r t2 i2 < <(_cpu_ticks); read -r r2 x2 < <(_net_bytes "$ifc")
    CPU_PCT=$(( (t2 - t1) > 0 ? 100 * ((t2 - t1) - (i2 - i1)) / (t2 - t1) : 0 ))
    NET_RX_RATE=$(( r2 - r1 )); NET_TX_RATE=$(( x2 - x1 ))
}

human_rate() { echo "$(human_kb $(( ${1:-0} / 1024 )))/s"; }

ports_page() {
    {
        echo "Programs waiting for connections (listening ports)."
        echo "public = reachable from the network, local = this server only."
        echo
        {
            printf 'PORT\tPROTO\tWHAT\tSCOPE\tPROGRAM\tFIREWALL\n'
            local proto port scope prog
            while read -r proto port scope prog; do
                printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$port" "$proto" "$(port_name "$port" "$proto" || true)" "$scope" "$prog" \
                    "$([[ $scope == public ]] && firewall_state_for "$proto" "$port" || echo "-")"
            done < <(listening_ports)
        } | table "5,6" 12
        echo
        echo "Close a port you do not need: stop its program (Services) or block it"
        echo "with the firewall (Security > Firewall)."
    } | ui_text "Open ports"
}
