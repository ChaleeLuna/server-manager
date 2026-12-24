# shellcheck shell=bash
# =============================================================================
#  Optimization - kernel / network / system tuning for speed and stability
#  (monitoring, disk, memory and updates have their own modules)
# =============================================================================

source_module_files "$(dirname "${BASH_SOURCE[0]}")"

optimize_menu() {
    local c n chk
    while :; do
        ui_info "Optimization" "Checking the server..."
        opt_scan; n=$(opt_issue_count)
        if (( n )); then chk="Optimization check - $n thing(s) to improve, start here"
        else chk="Optimization check - all good, see every check"; fi
        c=$(UI_NOTAGS=1 ui_menu "Optimization" "Tunes the kernel, network and system settings for speed and stability.
Every change is recorded and can be undone." \
            check    "$chk" \
            changes  "Changes made by this tool - see or undo each one" \
            help     "Help - what each setting does") || return
        case $c in
            check)    optimize_check_menu ;;
            changes)  changes_menu ;;
            help)     optimize_help ;;
        esac
    done
}

register_module "Optimization" "tune kernel, network, system" optimize_menu
