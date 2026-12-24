# shellcheck shell=bash
# =============================================================================
#  SERVER SETTINGS - hostname, timezone, time, language, scheduled tasks, power
# =============================================================================

source_module_files "$(dirname "${BASH_SOURCE[0]}")"

system_menu() {
    local c
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "Server Settings" "Name: $(hostname)   Time: $(date '+%a %d %b %H:%M')   Zone: $(current_tz)
Clock sync: $(time_synced && echo "on, in sync" || echo "NOT in sync")" \
            hostname "Hostname - change the server's name" \
            timezone "Timezone - now $(current_tz)" \
            time     "Date & time - automatic clock sync, or set by hand" \
            locale   "Language (locale) - message language, date format" \
            cron     "Scheduled tasks - cron jobs and timers (only shows)" \
            power    "Power - reboot or shut down, now or later" \
            help     "Help - what each setting does") || return
        case $c in
            hostname) hostname_change ;;
            timezone) timezone_menu ;;
            time)     time_menu ;;
            locale)   locale_menu ;;
            cron)     scheduled_tasks ;;
            power)    power_menu ;;
            help)     system_help ;;
        esac
    done
}

system_help() {
    ui_text "Help: Server settings" <<'EOF'
HOSTNAME
  Just a name - it does not change the IP or the domain. Visitors
  reach the server through DNS, not the hostname.

TIMEZONE
  Changes how times are shown (logs, cron). The clock itself stays
  correct. Cron jobs follow the new zone after the change.

TIME SYNC
  Keeps the clock exact using internet time servers (NTP). Always
  leave it on - a wrong clock breaks HTTPS certificates and logins.

LANGUAGE
  English is best on servers: error messages are easy to search.

SCHEDULED TASKS
  Read-only list of cron jobs and systemd timers, to see what runs
  at night (backups, cleanups, renewals).

POWER
  Reboot at a quiet time (03:00). Shut down only if you can start
  the server again from your hosting panel.
EOF
}

register_module "Server Settings" "hostname, timezone, time, language, power" system_menu
