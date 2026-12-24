# shellcheck shell=bash
# =============================================================================
#  90-update/update.sh - package updates summary + updating this tool itself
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

# ---- this tool -----------------------------------------------------------------
_tool_git() { # git as the owner of the folder (root in someone's repo is refused by git)
    local owner; owner=$(stat -c %U "$BASE_DIR")
    if [[ $owner == root ]]; then git -C "$BASE_DIR" "$@"
    else sudo -u "$owner" git -C "$BASE_DIR" "$@"; fi
}

tool_update() {
    local behind ahead changes log_text remote
    if ! command -v git >/dev/null || ! _tool_git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        ui_msg "Update $APP" "$APP v$VERSION, installed in $BASE_DIR.

This copy was not installed with git, so it cannot update itself.
To update: download the new version and copy it over this folder
(your settings live in $STATE_DIR and are kept)."
        return
    fi
    remote=$(_tool_git remote get-url origin 2>/dev/null) \
        || { ui_msg "Update $APP" "v$VERSION - this git copy has no 'origin' to update from."; return; }
    ui_info "Update $APP" "Checking $remote ..."
    if ! _tool_git fetch -q origin 2>/dev/null; then
        ui_msg "Update $APP" "Could not reach $remote (no internet, or a login is needed)."; return
    fi
    behind=$(_tool_git rev-list --count 'HEAD..@{u}' 2>/dev/null || echo 0)
    ahead=$(_tool_git rev-list --count '@{u}..HEAD' 2>/dev/null || echo 0)
    if (( behind == 0 )); then
        ui_msg "Update $APP" "v$VERSION is the newest version."; return
    fi
    changes=$(_tool_git status --porcelain --untracked-files=no)
    log_text=$(_tool_git log --oneline 'HEAD..@{u}' | head -n 15)
    if [[ -n $changes ]] || (( ahead > 0 )); then
        ui_msg "Update $APP" "$behind new change(s) are available, but this copy was edited by hand:
$changes
Update by hand:  cd $BASE_DIR && git pull"; return
    fi
    ui_yesno "Update $APP" "$behind new change(s) available:
$log_text

Install them now? The tool restarts afterwards." || return
    _tool_git merge --ff-only -q '@{u}' || { ui_msg "Update $APP" "Update failed - nothing was changed."; return; }
    log "tool updated: $(_tool_git rev-parse --short HEAD)"
    ui_msg "Update $APP" "Updated. Restarting..."
    clear
    exec bash "$BASE_DIR/server-manager.sh"
}
