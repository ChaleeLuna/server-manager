# shellcheck shell=bash
# =============================================================================
#  45-database - PostgreSQL in Docker (compose): databases, users, backups,
#                Google Drive copies (rclone), Telegram messages
#  config.sh  paths, settings, compose file     docker.sh  install, start, SQL
#  sql.sh     databases, users, passwords       backup.sh  backups, schedule
#  drive.sh   Google Drive (rclone)             restore.sh restore
#  menu.sh    menus                             help.sh    help text
# =============================================================================
source_module_files "$(dirname "${BASH_SOURCE[0]}")"

register_module "Database" "PostgreSQL in Docker: databases, users, backups" db_menu
