# shellcheck shell=bash
# =============================================================================
#  90-update/update.sh - package updates summary (this tool: selfupdate.sh)
# =============================================================================

reboot_needed() { [[ -f /var/run/reboot-required ]] || { command -v needs-restarting >/dev/null && ! needs-restarting -r >/dev/null 2>&1; }; }

# Refresh the lists, then show what is waiting
update_check() {
    update_package_lists || return
    update_list "Updates found"
}

update_list() { # [title]
    local rows n sec
    rows=$(pending_updates_table)
    n=$(grep -c . <<<"$rows"); sec=$(grep -c $'\tsecurity$' <<<"$rows")
    {
        if [[ -z $rows ]]; then
            echo "Everything is up to date."
        else
            echo "$n updates waiting, $sec of them security fixes."
            echo "Security updates first: Check for Update > Install security updates."
            echo
            { printf 'PACKAGE\tINSTALLED\tNEW\tTYPE\n'
              sort -t$'\t' -k4,4r -k1,1 <<<"$rows"; } | table "1,2,3" 30
        fi
        reboot_needed && { echo; echo "[!] A reboot is needed to finish earlier updates."; }
    } | ui_text "${1:-Waiting updates}"
}

update_auto_menu() {
    if autoupd_enabled; then
        ui_yesno "Automatic updates" "Automatic security updates are ON (recommended).
Security fixes install by themselves every day; nothing else changes and
the server is not rebooted.

Turn them OFF?" || return
        undo_autoupd
        ui_msg "Automatic updates" "Automatic updates are off. Remember to update by hand every week."
    else
        ui_yesno "Automatic updates" "Automatic security updates are OFF.
Turning them on installs only security fixes, every day, without reboot.
Recommended for a server you look after alone. Turn ON?" || return
        opt_fix_autoupd
    fi
}
