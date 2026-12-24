# shellcheck shell=bash
# =============================================================================
#  45-database - PostgreSQL in Docker (compose): databases, users, backups,
#                Google Drive copies (rclone), Telegram messages
# =============================================================================
source_module_files "$(dirname "${BASH_SOURCE[0]}")"

db_menu() { ui_msg "Database" "Coming soon"; }

register_module "Database" "PostgreSQL in Docker: databases, users, backups" db_menu
