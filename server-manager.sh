#!/usr/bin/env bash
# =============================================================================
#  server-manager.sh - Terminal UI for managing a Linux server
#
#  Layout
#    server-manager.sh                 entry point (this file)
#    lib/core.sh                       config, logging, module registry, main menu
#    lib/ui.sh                         whiptail / dialog / plain UI + table renderer
#    lib/shared/*.sh                   helpers used by several modules (accounts,
#                                      sshd config, SSH keys, system facts)
#    lib/modules/<NN-name>/module.sh   one folder per main-menu module (auto-loaded,
#                                      sorted by folder name: 10-monitor, 12-alerts ...)
#
#  Add a new module
#    1. mkdir lib/modules/NN-<name>       (the number sets the menu position)
#    2. create lib/modules/NN-<name>/module.sh that defines a menu function and calls
#           register_module "<Name>" "<short description>" <menu_function>
#
#  Options
#    SERVER_MANAGER_UI=plain|whiptail|dialog ./server-manager.sh   force a UI
#    ./server-manager.sh --alerts-run    one alert check (used by the systemd timer)
#    ./server-manager.sh --db-backup     back up PostgreSQL (used by the systemd timer)
#    ./server-manager.sh --server-backup back up this server (used by the systemd timer)
#    ./server-manager.sh --deploy <app>  deploy an app (used by its GitHub runner)
#    ./server-manager.sh --restore-test  weekly restore test (started by the alerts check)
#    ./server-manager.sh --web-read      answers one question of the website (JSON, only reads)
#  Requires: Linux, bash 4+, root (re-runs itself with sudo when needed)
# =============================================================================

set -o pipefail

SELF="$(readlink -f "${BASH_SOURCE[0]}")"
BASE_DIR="$(dirname "$SELF")"
export SM_BASE_DIR="$BASE_DIR"
LIB_DIR="$BASE_DIR/lib"

if [[ "$(uname -s)" != "Linux" ]]; then
    echo "This tool manages a Linux server. Run it on the server, not on $(uname -s)." >&2
    exit 1
fi
if (( BASH_VERSINFO[0] < 4 )); then
    echo "bash 4 or newer is required." >&2
    exit 1
fi
if (( EUID != 0 )); then
    command -v sudo >/dev/null 2>&1 && exec sudo -E -- bash "$SELF" "$@"
    echo "Please run as root." >&2
    exit 1
fi

# shellcheck source=lib/core.sh
source "$LIB_DIR/core.sh"
# shellcheck source=lib/ui.sh
source "$LIB_DIR/ui.sh"
case ${1:-} in --alerts-run|--db-backup|--server-backup|--deploy|--restore-test|--restore-test-work|--web-read) true ;; *) false ;; esac && SERVER_MANAGER_UI=plain   # background job: no screen
core_init || exit 1

shopt -s nullglob
for shared in "$LIB_DIR"/shared/*.sh; do
    # shellcheck disable=SC1090
    source "$shared"
done
for module in "$LIB_DIR"/modules/*/module.sh; do
    # shellcheck disable=SC1090
    source "$module"
done
shopt -u nullglob

if [[ ${1:-} == --alerts-run ]]; then
    alerts_run
    exit $?
fi
if [[ ${1:-} == --db-backup ]]; then
    db_backup_cli
    exit $?
fi
if [[ ${1:-} == --server-backup ]]; then
    sb_backup_cli
    exit $?
fi
if [[ ${1:-} == --restore-test ]]; then
    alerts_load; rt_cli
    exit $?
fi
if [[ ${1:-} == --restore-test-work ]]; then
    alerts_load; rt_work
    exit $?
fi
if [[ ${1:-} == --deploy ]]; then
    dp_deploy_cli "${2:-}"
    exit $?
fi
if [[ ${1:-} == --web-read ]]; then
    wb_read
    exit $?
fi

wb_after_update
log "---- session start (ui=$UI)"
main_menu
log "---- session end"
