# shellcheck shell=bash
# =============================================================================
#  Disk Manager - disks, biggest folders and files, cleanup
# =============================================================================

source_module_files "$(dirname "${BASH_SOURCE[0]}")"

disk_menu() {
    local c worst wmnt
    while :; do
        read -r worst wmnt < <(disk_usage_list | sort -rn | head -n1)
        c=$(UI_NOTAGS=1 ui_menu "Disk Manager" "Fullest disk: $wmnt $(bar "${worst:-0}" 10) ${worst:-0}%   Free on /: $(human_kb "$(df -Pk / | awk 'NR == 2 {print $4}')")
Keep at least 15% free - a full disk breaks databases and logins." \
            overview "Disks and partitions - size, used, free, type (only shows)" \
            folders  "Biggest folders - open them to see what takes the space" \
            files    "Biggest files - see, empty or delete them" \
            cleanup  "Free disk space - remove caches, old logs, packages" \
            deleted  "Deleted but open - files still holding space (only shows)" \
            help     "Help - what to do when the disk is full") || return
        case $c in
            overview) disks_overview ;;
            folders)  disk_explore / ;;
            files)    big_files ;;
            cleanup)  cleanup_menu ;;
            deleted)  deleted_open_files ;;
            help)     disk_help ;;
        esac
    done
}

disk_help() {
    ui_text "Help: Disk" <<'EOF'
DISK FULL? IN THIS ORDER
  1. Free disk space   safe cleanup: package cache, old logs, unused
                       packages and kernels, temp files.
  2. Biggest folders   find where the space went (often /var/log,
                       /var/lib/docker, backups, uploads).
  3. Biggest files     old backups, dumps, huge logs.
  4. Deleted files     "disk full but I deleted everything": a
                       running program still holds a deleted file -
                       restart that program.

EMPTY vs DELETE
  A log file that a program is writing to: use "Empty it". Deleting
  it does not free space until the program restarts.

DO NOT DELETE
  Files in /usr, /bin, /lib, /boot, /etc, /var/lib/dpkg - this tool
  refuses those. Remove software with the package manager instead.

INODES
  Shown in Disks. 100% means no new file can be created even with
  free space - usually millions of tiny cache / session files.
EOF
}

register_module "Disk Manager" "big files, folders, cleanup" disk_menu
