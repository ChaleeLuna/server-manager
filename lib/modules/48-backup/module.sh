# shellcheck shell=bash
# =============================================================================
#  48-backup - Server backup: one encrypted file (settings, users, system tuning,
#              firewall, database dumps) on this server and Google Drive; restore
#              a new server from it
#  config.sh   paths, settings, the key       collect.sh  the parts of a backup
#  backup.sh   run, keep, Drive, schedule      open.sh     decrypt + check
#  restore.sh  put each part back              menu.sh     menu + restore flow
#  help.sh     help text
# =============================================================================
source_module_files "$(dirname "${BASH_SOURCE[0]}")"

register_module "Server backup" "settings, users, firewall, DB to Drive" sb_menu
