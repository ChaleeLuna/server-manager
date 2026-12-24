# shellcheck shell=bash
# =============================================================================
#  Check for Update - packages, security fixes, automatic updates, this tool
# =============================================================================

source_module_files "$(dirname "${BASH_SOURCE[0]}")"

update_menu() {
    [[ $(pkg_mgr) == none ]] && ui_msg "Check for Update" "No apt or dnf found - only 'Update this tool' works here."
    local c status
    while :; do
        status="Automatic security updates: $(autoupd_enabled && echo ON || echo "OFF (recommended: on)")"
        reboot_needed && status+="
[!] Reboot needed to finish earlier updates (Server Settings > Power)."
        c=$(ui_menu "Check for Update" "$status" \
            check    "Check now - refresh and list waiting updates" \
            security "Install security updates only (safest)" \
            all      "Install all updates" \
            auto     "Automatic security updates - on / off" \
            tool     "Update $APP itself (v$VERSION)" \
            help     "Help - how to update safely") || return
        case $c in
            check)    update_check ;;
            security) ui_yesno "Security updates" "Install all waiting security fixes now?" && install_security_updates ;;
            all)      ui_yesno "All updates" "Install ALL waiting updates now?
Services may restart for a moment. Config files you changed are kept." && opt_run_updates ;;
            auto)     update_auto_menu ;;
            tool)     tool_update ;;
            help)     update_help ;;
        esac
    done
}

update_help() {
    ui_text "Help: Updates" <<'EOF'
WHY UPDATE
  Most break-ins use holes that were fixed months ago. Updates close
  them. Security updates are small and rarely break anything.

A SAFE ROUTINE
  - Turn on automatic security updates (once).
  - Every week or two: Check now, then Install all updates.
  - When "Reboot needed" shows: reboot at a quiet time
    (Server Settings > Power > tonight 03:00). Kernel fixes only
    work after a reboot.
  - What was installed, also automatically: Log Viewer > Updates.
  - Big version upgrades (Ubuntu 22.04 -> 24.04) are NOT done here:
    take a backup and use  do-release-upgrade  by hand.

BEFORE BIG UPDATES
  Have a backup / snapshot of the server, and make sure you can log
  in again (SSH key works, or a console from your hosting).

UPDATE THIS TOOL
  Works when the tool was installed with  git clone : it fetches new
  changes and restarts. Your settings in /var/lib/server-manager
  are kept.
EOF
}

register_module "Check for Update" "packages, security, this tool" update_menu
