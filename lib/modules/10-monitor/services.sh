# shellcheck shell=bash
# =============================================================================
#  10-monitor/services.sh - systemd services: failed, running, boot time
# =============================================================================

services_menu() {
    has_systemd || { ui_msg "Services" "This server does not use systemd."; return; }
    local c nf
    while :; do
        nf=$(failed_services | wc -l)
        c=$(UI_NOTAGS=1 ui_menu "Services" "A service is a program that runs in the background (web server, database ...).
Failed: $nf" \
            failed  "Failed services ($nf) - see why it failed, restart it" \
            running "Running services - restart, stop or read the logs" \
            all     "All installed services - start, stop, start at boot" \
            boot    "Boot time - which services slow down booting (only shows)") || return
        case $c in
            failed)  services_list failed ;;
            running) services_list running ;;
            all)     services_list all ;;
            boot)    boot_page ;;
        esac
    done
}

services_list() { # failed|running|all
    local state="$1" items=() unit desc c args=(--type=service --no-legend --plain)
    [[ $state == all ]] && args+=(--all) || args+=(--state="$state")
    while read -r unit _ _ _ desc; do
        [[ $unit == *.service ]] && items+=("${unit%.service}" "$desc")
    done < <(systemctl list-units "${args[@]}" 2>/dev/null)
    if (( ${#items[@]} == 0 )); then
        case $state in
            failed) ui_msg "Services" "No failed services - everything that should run is running." ;;
            *)      ui_msg "Services" "No services found." ;;
        esac
        return
    fi
    while :; do
        c=$(ui_menu "Services: $state" "Choose a service:" "${items[@]}") || return
        service_actions "$c"
        [[ $state == failed ]] && return
    done
}

service_actions() { # unit (without .service)
    local u="$1" c active enabled
    while :; do
        active=$(systemctl is-active "$u" 2>/dev/null)
        enabled=$(systemctl is-enabled "$u" 2>/dev/null)
        c=$(UI_NOTAGS=1 ui_menu "Service: $u" "$(systemctl show -p Description --value "$u" 2>/dev/null)
Now: $active    At boot: $enabled" \
            logs    "Logs - last lines, often shows why it failed (only shows)" \
            status  "Status - full systemctl status (only shows)" \
            restart "Restart - stop it and start it again now" \
            start   "Start - run it now" \
            stop    "Stop - end it now (it still starts at boot if enabled)" \
            enable  "Start at boot - turn automatic start ON" \
            disable "No start at boot - turn automatic start OFF") || return
        case $c in
            logs)    journalctl -u "$u" -n 60 --no-pager 2>&1 | ui_text "Logs: $u" ;;
            status)  systemctl status "$u" --no-pager -l 2>&1 | ui_text "Status: $u" ;;
            restart) service_guard "$u" restart && run systemctl restart "$u" && service_result "$u" ;;
            start)   run systemctl start "$u" && service_result "$u" ;;
            stop)    service_guard "$u" stop && run systemctl stop "$u" && service_result "$u" ;;
            enable)  run systemctl enable "$u" && ui_msg "Service" "$u will start at boot." ;;
            disable) service_guard "$u" disable && run systemctl disable "$u" && ui_msg "Service" "$u will not start at boot." ;;
        esac
    done
}

# Warn before stopping things that cut off access or break the system
service_guard() { # unit action
    case $1 in
        ssh|sshd)
            [[ $2 == restart ]] && return 0      # restart keeps open sessions
            ui_yesno "Warning" "Stopping/disabling '$1' blocks ALL remote logins - including yours
once this session ends. Only the console would still work. Continue?" ;;
        systemd-*|dbus|dbus-broker|networking|NetworkManager|systemd-networkd|cron|crond|rsyslog)
            ui_yesno "Warning" "'$1' is a core system service. Stopping or disabling it can break the server.
Continue?" ;;
        *) ui_yesno "Confirm" "$2 '$1'?" ;;
    esac
}

service_result() {
    sleep 1
    local s; s=$(systemctl is-active "$1" 2>/dev/null)
    if [[ $s == active ]]; then
        ui_msg "Service" "$1 is running."
    else
        ui_msg "Service" "$1 is now: $s
Last log lines:
$(journalctl -u "$1" -n 8 --no-pager 2>/dev/null | cut -c1-200)"
    fi
}

boot_page() {
    {
        systemd-analyze time 2>&1 | head -n 3
        echo
        echo "Slowest services at boot:"
        systemd-analyze blame 2>/dev/null | head -n 20 | sed 's/^/  /'
        echo
        echo "Tip: a slow service you do not need can be disabled in"
        echo "Services > All installed services."
    } | ui_text "Boot time"
}
