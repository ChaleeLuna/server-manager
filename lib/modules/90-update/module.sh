# shellcheck shell=bash
# =============================================================================
#  Updates - packages, security fixes, automatic updates, this tool
# =============================================================================

source_module_files "$(dirname "${BASH_SOURCE[0]}")"

update_menu() {
    [[ $(pkg_mgr) == none ]] && ui_msg "Updates" "No apt or dnf found - only 'Update server-manager' works here."
    local c status prev back
    while :; do
        status="Automatic security updates: $(autoupd_enabled && echo ON || echo "OFF (recommended: on)")"
        reboot_needed && status+="
[!] Reboot needed to finish earlier updates (Server Settings > Power)."
        back=()
        prev=$(selfupdate_prev_version) && back=(rollback "Go back to the previous version - v$prev of $APP")
        c=$(UI_NOTAGS=1 ui_menu "Updates" "$status" \
            check    "Check now - list waiting updates (installs nothing)" \
            security "Install security updates - only security fixes (safest)" \
            all      "Install all updates - every waiting package (asks first)" \
            auto     "Automatic updates - install security fixes daily, on / off" \
            tool     "$(tool_menu_label)" \
            "${back[@]}" \
            folders  "Folders - keep the tool, apps and database in /opt" \
            help     "Help - how to update safely") || return
        case $c in
            check)    update_check ;;
            security) ui_yesno "Security updates" "Install all waiting security fixes now?" && install_security_updates ;;
            all)      ui_yesno "All updates" "Install ALL waiting updates now?
Services may restart for a moment. Config files you changed are kept." && opt_run_updates ;;
            auto)     update_auto_menu ;;
            tool)     tool_update ;;
            rollback) tool_rollback ;;
            folders)  layout_menu ;;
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
  Updates come from the GitHub Releases of ChaleeLuna/server-manager.
  The menu shows when a new version is out; its release notes are
  shown before anything is installed. The download is checked first,
  then the tool's folder is replaced and the tool restarts.
  Settings in /etc/server-manager and /var/lib/server-manager are
  kept. The previous version stays next to the tool's folder
  (<folder>.prev): "Go back to the previous version" restores it.

FOLDERS
  A new server has everything of this tool in /opt:
    /opt/server-manager   this tool
    /opt/postgresql       the PostgreSQL data
    /opt/apps             the releases of your apps
    /opt/actions-runner   the GitHub runners
  An older server is moved with Updates > Folders, one part at a
  time. The old place becomes a link, so nothing that names it breaks:
  do not delete those links.
  Settings and passwords stay in /etc/server-manager, backups in
  /var/backups/server-manager, history in /var/lib/server-manager.
EOF
}

register_module "Updates" "packages, security, this tool" update_menu
