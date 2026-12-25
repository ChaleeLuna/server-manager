# shellcheck shell=bash
# =============================================================================
#  44-docker - Docker on this server: containers, logs, disk use, open ports,
#              install (the installer itself is lib/shared/docker.sh)
#  menu.sh        menu and header         containers.sh  list, actions, logs
#  disk.sh        disk use, cleanup       ports.sh       ports open to outside
#  help.sh        help text
# =============================================================================
source_module_files "$(dirname "${BASH_SOURCE[0]}")"

register_module "Docker" "containers, logs, disk use, open ports" dk_menu
