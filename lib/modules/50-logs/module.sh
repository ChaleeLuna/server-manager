# shellcheck shell=bash
# =============================================================================
#  Log Viewer - errors, logins, services, kernel, web, firewall, updates, search
#  Works with the systemd journal and falls back to /var/log files.
# =============================================================================

source_module_files "$(dirname "${BASH_SOURCE[0]}")"

LOG_LINES=300          # how many lines a log page shows

logs_menu() {
    local c
    while :; do
        c=$(ui_menu "Log Viewer" "Logs record what happens on the server. Start with 'Recent errors'.
Newest lines are at the BOTTOM of each page." \
            errors   "Recent errors - what went wrong (24 h)" \
            logins   "Logins - SSH successes, failures, attackers" \
            service  "Log of one service (web server, database ...)" \
            system   "System log - everything (last $LOG_LINES lines)" \
            kernel   "Kernel - hardware, disk, out-of-memory" \
            boot     "Boot - problems during the last start" \
            web      "Web server logs (nginx / apache)" \
            firewall "Firewall - blocked connections" \
            fail2ban "fail2ban - bans and unbans" \
            updates  "Package installs and updates" \
            tool     "Changes made with this tool (audit log)" \
            search   "Search all logs for a word" \
            file     "Open any log file in /var/log" \
            follow   "Follow a log live (Ctrl+C to stop)" \
            help     "Help - reading logs") || return
        case $c in
            errors)   log_errors ;;
            logins)   log_logins ;;
            service)  log_service ;;
            system)   log_system ;;
            kernel)   log_kernel ;;
            boot)     log_boot ;;
            web)      log_web ;;
            firewall) log_firewall ;;
            fail2ban) log_file_view /var/log/fail2ban.log "fail2ban" ;;
            updates)  log_updates ;;
            tool)     grep -v -- '---- session' "$LOG_FILE" 2>/dev/null | tail -n "$LOG_LINES" \
                          | or_none "No changes made with this tool yet." | ui_text "Audit log" ;;
            search)   log_search ;;
            file)     log_pick_file ;;
            follow)   log_follow ;;
            help)     logs_help ;;
        esac
    done
}

logs_help() {
    ui_text "Help: Logs" <<'EOF'
WHERE TO LOOK
  Something broke?        Recent errors, then the service's own log.
  Site down?              Service log (nginx / apache / php-fpm) and
                          Web server logs (error.log).
  Server slow / crashed?  Kernel (out-of-memory, disk errors).
  Who logged in?          Logins.
  Under attack?           Logins (failed attempts by IP) and Firewall.

READING A LINE
  Dec 24 10:15:02 web1 sshd[1234]: Failed password for root from
  203.0.113.5 port 52144 ssh2
  = date/time, server name, program[process id]: message

TIPS
  - Newest lines are at the bottom of each page.
  - Search all logs finds a word everywhere (an IP, a user, an
    error code).
  - Follow a log live shows new lines as they happen - useful
    while you test something. Ctrl+C stops it.
EOF
}

register_module "Log Viewer" "errors, logins, services, audit log" logs_menu
