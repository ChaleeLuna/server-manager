# shellcheck shell=bash
# =============================================================================
#  45-database - PostgreSQL in Docker (compose): databases, users, backups,
#                Google Drive copies (rclone), Telegram messages
# =============================================================================
source_module_files "$(dirname "${BASH_SOURCE[0]}")"

db_menu() {
    local c items
    while :; do
        db_load
        items=()
        if db_installed; then
            items+=(
                    status  "Status - databases, users, last backup (only shows)"
                    start   "Start - run PostgreSQL"
                    stop    "Stop - apps lose the database until Start"
                    restart "Restart - stop and start it again now"
            )
        else
            items+=(
                    install "Install PostgreSQL - in Docker, local port only"
            )
        fi
        c=$(UI_NOTAGS=1 ui_menu "Database" "PostgreSQL: $(db_installed && { db_state || true; } || echo "not installed")" \
            "${items[@]}") || return
        case $c in
            install) db_install ;;
            status)  db_status_text | ui_text "Database status" ;;
            start)   db_start || ui_msg "Database" "PostgreSQL did not start. See: docker logs $DB_CT" ;;
            stop)    ui_yesno "Database" "Stop PostgreSQL? Apps using it stop working until Start." && db_stop ;;
            restart) db_restart || ui_msg "Database" "PostgreSQL did not come back. See: docker logs $DB_CT" ;;
        esac
    done
}

register_module "Database" "PostgreSQL in Docker: databases, users, backups" db_menu
