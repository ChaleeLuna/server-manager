# shellcheck shell=bash
# =============================================================================
#  Security - security audit, firewall, blocking IPs, fail2ban, security updates
# =============================================================================

source_module_files "$(dirname "${BASH_SOURCE[0]}")"

security_main_menu() {
    local c n audit fw f2b
    while :; do
        ui_info "Security" "Checking the server..."
        sec_scan; n=$(sec_issue_count)
        if (( n )); then audit="Security audit - $n to improve  <- start here"; else audit="Security audit - all good"; fi
        if ufw_active; then fw="ON"; elif ufw_installed; then fw="OFF"; else fw="not installed"; fi
        if f2b_running; then f2b="running"; elif f2b_installed; then f2b="stopped"; else f2b="not installed"; fi
        c=$(ui_menu "Security" "Firewall: $fw   fail2ban: $f2b   Security updates waiting: $(security_updates_count) (install: Check for Update)" \
            audit    "$audit" \
            firewall "Firewall (UFW) - allow / close ports ($fw)" \
            blockip  "Block / unblock an IP address" \
            fail2ban "fail2ban - auto-ban password guessers ($f2b)" \
            help     "Help - recommended setup in 6 steps") || return
        case $c in
            audit)    security_menu ;;
            firewall) firewall_menu ;;
            blockip)  blockip_menu ;;
            fail2ban) fail2ban_menu ;;
            help)     help_safe ;;
        esac
    done
}


register_module "Security" "audit, firewall, fail2ban, block IP" security_main_menu
