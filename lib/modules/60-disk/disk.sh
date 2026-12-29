# shellcheck shell=bash
# =============================================================================
#  60-disk/disk.sh - disks overview, biggest folders / files, deleted-but-open files
# =============================================================================

# Disk usage explorer: biggest folders first, Enter = open, .. = up
disk_explore() {
    local dir="${1:-/}" c items size path total
    while :; do
        ui_info "Disk usage" "Measuring $dir - this can take a minute on big disks..."
        items=()
        [[ $dir != / ]] && items+=(".." "Up one folder - $(dirname "$dir")")
        total=""
        while read -r size path; do
            if [[ $path == "$dir" ]]; then total=$size; continue; fi
            items+=("$path" "$(human_kb "$size")")
        done < <(timeout 180 du -xk --max-depth=1 "$dir" 2>/dev/null | sort -rn | head -n 21)
        c=$(ui_menu "Disk usage: $dir" "Total: $(human_kb "${total:-0}")   (biggest first, this disk only)
Enter = open a folder, Esc = back. To free space: Free disk space." "${items[@]}") || return
        if [[ $c == ".." ]]; then dir=$(dirname "$dir")
        elif [[ -d $c ]]; then dir=$c
        fi
    done
}

disks_overview() {
    {
        echo "FILESYSTEMS (space)"
        {
            printf 'MOUNT\tSIZE\tUSED\tFREE\tUSE\tTYPE\n'
            df -PkT -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs 2>/dev/null | awk 'NR > 1 {print $7, $3, $4, $5, $6, $2}' \
                | while read -r m s u f p t; do
                    printf '%s\t%s\t%s\t%s\t%s %s\t%s\n' "$m" "$(human_kb "$s")" "$(human_kb "$u")" "$(human_kb "$f")" "$(bar "${p%\%}" 10)" "$p" "$t"
                done
        } | table 1 | sed 's/^/  /'
        echo
        if declare -F al_forecast_text >/dev/null; then
            echo "FORECAST (at the current rate)"
            local m
            while read -r m _ _; do
                [[ -n $m ]] && printf "  %-20s %s\n" "$m" "$(al_forecast_text "$m")"
            done < <(_al_disk_bytes)
            echo
        fi
        echo "FILES (inodes) - every file uses one; 100% = no new files possible"
        df -Pi -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs 2>/dev/null | awk 'NR > 1 && $5 != "-" {printf "  %-20s %5s used\n", $6, $5}'
        echo
        echo "DISKS AND PARTITIONS"
        lsblk -e 1,7,11,43 -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT,ROTA 2>/dev/null | awk 'NR == 1 || $2 != "0B"' | sed 's/ROTA$/HDD?/; s/^/  /'
        echo "  (HDD? 1 = spinning disk, 0 = SSD)"
    } | ui_text "Disks"
}

# Protected locations: never offer to delete files here
_protected_path() {
    case $1 in
        /usr/*|/bin/*|/sbin/*|/lib/*|/lib64/*|/boot/*|/etc/*|/proc/*|/sys/*|/dev/*|/var/lib/dpkg/*|/var/lib/rpm/*|/snap/*|/swapfile) return 0 ;;
    esac
    return 1
}

big_files() {
    local dir min items=() size f c
    items=(/ "the whole disk")
    for f in /var /var/log /var/lib/docker /home /srv /opt /root /tmp; do [[ -d $f ]] && items+=("$f" ""); done
    dir=$(choose "Biggest files" "Search in which folder?" "" "Folder, e.g. /var/www (/ = whole disk):" "${items[@]}") || return
    items=()
    [[ -d $dir ]] || { ui_msg "Biggest files" "Folder not found: $dir"; return; }
    min=$(choose_num "Biggest files" "Only files bigger than (MB):" 100 MB 10 50 100 500 1000 5000) || return
    [[ $min =~ ^[0-9]+$ ]] || return
    ui_info "Biggest files" "Searching $dir for files over $min MB..."
    while read -r size f; do
        items+=("$f" "$(human_kb "$size")  $(date -r "$f" '+%Y-%m-%d')")
    done < <(timeout 300 find "$dir" -xdev -type f -size +"${min}"M -printf '%k %p\n' 2>/dev/null | sort -rn | head -n 40)
    (( ${#items[@]} )) || { ui_msg "Biggest files" "No files over $min MB in $dir."; return; }
    while :; do
        c=$(ui_menu "Biggest files" "Files over $min MB in $dir (biggest first, date = last change).
Choose a file to see what you can do with it." "${items[@]}") || return
        file_actions "$c"
        [[ -e $c ]] || return      # list is stale after a delete
    done
}

file_actions() { # path
    local f="$1" c users
    users=$(command -v fuser >/dev/null && fuser "$f" 2>/dev/null | xargs)
    c=$(UI_NOTAGS=1 ui_menu "File" "$f
Size: $(du -h "$f" | cut -f1)   Changed: $(date -r "$f" '+%F %H:%M')   Owner: $(stat -c %U "$f")
$( [[ -n $users ]] && echo "IN USE by process $users")" \
        info     "What is it - file type and the package it belongs to" \
        empty    "Empty it - keep the file, size 0 (for big log files)" \
        delete   "Delete it - remove the file (cannot be undone)") || return
    case $c in
        info)   { file "$f" 2>/dev/null; echo; echo "Belongs to package: $(dpkg -S "$f" 2>/dev/null || rpm -qf "$f" 2>/dev/null || echo "none (created by a program or a user)")"; } | ui_text "File info" ;;
        empty)  _protected_path "$f" && { ui_msg "Not allowed" "$f is a system file."; return; }
                ui_yesno "Empty file" "Empty $f? Its content is lost, the file stays.
Good for a huge log that a running program still writes to." && run truncate -s 0 "$f" && ui_msg "Empty file" "Done." ;;
        delete) _protected_path "$f" && { ui_msg "Not allowed" "$f is a system file - remove it with the package manager instead."; return; }
                [[ -n $users ]] && ui_msg "Note" "A program still has this file open: the space is only freed when that program restarts.
For logs, 'Empty it' frees the space immediately."
                ui_yesno "Delete file" "Delete $f permanently?" && run rm -f "$f" && ui_msg "Delete" "Deleted." ;;
    esac
}

# Files that were deleted but are still open: the disk space is not freed yet
deleted_open_files() {
    ui_info "Deleted files" "Looking for deleted files still held open..."
    local rows
    rows=$(find /proc/[0-9]*/fd -lname '*(deleted)' -printf '%p\t%l\n' 2>/dev/null | while IFS=$'\t' read -r fd target; do
        pid=$(cut -d/ -f3 <<<"$fd")
        size=$(stat -Lc %s "$fd" 2>/dev/null || echo 0)
        (( size > 1048576 )) || continue
        printf '%s\t%s\t%s\t%s\n' "$(( size / 1024 ))" "$pid" "$(ps -o comm= -p "$pid")" "${target% (deleted)}"
    done | sort -rn | head -n 30)
    {
        if [[ -z $rows ]]; then
            echo "No big deleted files are held open. Good."
        else
            echo "These files were deleted, but a program still has them open, so the"
            echo "space is NOT free yet. Restart the program (Live Status > Services) to"
            echo "free it."
            echo
            { printf 'SIZE\tPID\tPROGRAM\tDELETED FILE\n'
              while IFS=$'\t' read -r kb pid comm path; do printf '%s\t%s\t%s\t%s\n' "$(human_kb "$kb")" "$pid" "$comm" "$path"; done <<<"$rows"
            } | table 4
        fi
    } | ui_text "Deleted but still open"
}
