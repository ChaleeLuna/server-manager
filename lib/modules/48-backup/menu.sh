# shellcheck shell=bash
# =============================================================================
#  48-backup/menu.sh - the Server backup menu and the restore flow
# =============================================================================

# _sb_key_screen <intro>  - the key on a text screen read from a file, so it is never on
# a command line where other users could see it (ps)
_sb_key_screen() {
    { echo "$1"; echo; echo "    $(sb_key_show)"; echo
      echo "Write it down somewhere that is not this server (a password manager)."
      echo "Without it no backup can be restored - nobody can open them, not even you."; } | ui_text "Backup key"
    [[ -n ${TMP_FILE:-} ]] && : >"$TMP_FILE"     # ui_text kept a copy there
}

# sb_key_first_time  - makes the key, shows it, keeps it only after "I wrote it down"
sb_key_first_time() {
    sb_key_new >/dev/null
    _sb_key_screen "This is the key that opens your server backups:"
    if ui_yesno "Backup key" "I wrote the key down somewhere that is not this server."; then
        log "server backup: key made"; return 0
    fi
    rm -f "$SB_KEY"
    ui_msg "Backup key" "No key kept and no backup made. Come back when you can write it down."
    return 1
}

_sb_header() {
    echo "Last backup: $(cat "$STATE_DIR/server-last-backup" 2>/dev/null || echo never)"
    echo "Key: $(sb_key_have && echo made || echo "not made yet")   Schedule: $SB_SCHEDULE"
    if db_drive_ready; then echo "Google Drive: connected - folder $(sb_drive_dir)"
    else echo "Google Drive: not connected - backups stay on this server only"; fi
}

_sb_list_text() {
    local l
    echo "On this server ($SB_DIR):"
    l=$(sb_local_list)
    if [[ -n $l ]]; then while read -r f; do echo "  $f  $(du -h "$SB_DIR/$f" | cut -f1)"; done <<<"$l"; else echo "  none"; fi
    echo
    if db_drive_ready; then
        echo "On Google Drive ($(sb_drive_dir)):"
        l=$(sb_drive_list)
        if [[ -n $l ]]; then sed 's/^/  /' <<<"$l"; else echo "  none"; fi
    else
        echo "Google Drive: not connected."
    fi
}

_sb_schedule_menu() {
    local t kl kd
    t=$(choose_time "Schedule" "Daily backup, now: $SB_SCHEDULE (server time $(date '+%H:%M %Z') now)" "${SB_SCHEDULE/off/03:30}" "No automatic backups") || return
    if [[ $t == off ]]; then
        if sb_schedule_set off; then ui_msg "Schedule" "Automatic server backups are off."
        else ui_msg "Schedule" "Could not set the schedule."; fi
        return
    fi
    kl=$(choose_num "Schedule" "How many backups to keep on this server (1-99):" "$SB_KEEP_LOCAL" backups 1 3 7 14 30) || return
    kd=$(choose_num "Schedule" "How many backups to keep on Google Drive (1-99):" "$SB_KEEP_DRIVE" backups 7 14 30 60 90) || return
    [[ $kl =~ ^[0-9]{1,2}$ && $kl -ge 1 && $kd =~ ^[0-9]{1,2}$ && $kd -ge 1 ]] || { ui_msg "Schedule" "Keep counts are 1-99."; return; }
    if ! sb_key_have; then sb_key_first_time || return; fi
    SB_KEEP_LOCAL=$kl SB_KEEP_DRIVE=$kd; sb_save
    if sb_schedule_set "$t"; then ui_msg "Schedule" "Server backup: $t, keep $kl here and $kd on Drive."
    else ui_msg "Schedule" "Could not set the schedule."; fi
}

sb_menu() {
    local c
    while :; do
        sb_load
        c=$(UI_NOTAGS=1 ui_menu "Server backup" "$(_sb_header)" \
            backup   "Backup now - settings, users, firewall, database -> Drive" \
            schedule "Schedule - now: $SB_SCHEDULE" \
            list     "Backups - list what is on Drive and on this server" \
            restore  "Restore - rebuild this server from a backup" \
            key      "Backup key - show the key again" \
            drive    "Google Drive - connect the same link Database uses" \
            help     "Help - what is saved, the key, restoring a server") || return
        case $c in
            backup)
                sb_key_have || sb_key_first_time || continue
                ui_info "Server backup" "Backing up..."
                sb_backup_run; [[ $? == 2 ]] || ui_msg "Server backup" "$(cat "$STATE_DIR/server-last-backup" 2>/dev/null)" ;;
            schedule) _sb_schedule_menu ;;
            list)     _sb_list_text | ui_text "Backups" ;;
            restore)  sb_restore_flow ;;
            key)
                if ! sb_key_have; then ui_msg "Backup key" "No key yet - it is made on the first Backup now."
                elif ui_yesno "Backup key" "Show the backup key on screen now?"; then
                    _sb_key_screen "The key that opens this server's backups:"
                fi ;;
            drive)
                if db_drive_ready; then ui_msg "Google Drive" "Connected. Server backups go to $(sb_drive_dir)."
                else db_drive_connect; fi ;;
            help)     sb_help ;;
        esac
    done
}

# ---- restore ------------------------------------------------------------------------
# _sb_files_here  - backup files in the tool's folder and where a copied file usually lands
_sb_files_here() {
    find "$SB_DIR" ${SB_LOOK:-/root /home /tmp /opt /srv} -maxdepth 3 -type f -name 'server-*.tar.gz.gpg' -printf '%T@ %p\n' 2>/dev/null |
        sort -rn | cut -d' ' -f2- | awk '!seen[$0]++' | head -n 40
}

# _sb_pick_file <tmp>  - sets SB_PICKED to the backup file (downloaded into <tmp> when from
# Drive). Runs in the caller's shell: rclone install and Drive connect print to the
# screen, and that must not end up in the file name.
_sb_pick_file() {
    local tmp=$1 src host f items=() h
    SB_PICKED=""
    src=$(UI_NOTAGS=1 ui_menu "Restore from" "Where is the backup?" \
        drive "From Google Drive - pick the old server and a backup" \
        file  "A file on this server - e.g. copied here with scp") || return 1
    if [[ $src == file ]]; then
        while read -r f; do items+=("$f" "$(du -h "$f" 2>/dev/null | cut -f1)"); done < <(_sb_files_here)
        f=$(choose "Restore" "Backup files found on this server, newest first" "" \
            "Full path of the backup file (server-....tar.gz.gpg):" "${items[@]}") || return 1
        [[ -s $f ]] || { ui_msg "Restore" "File not found: $f"; return 1; }
        SB_PICKED=$f; return 0
    fi
    db_drive_ready || db_drive_connect >&2 || return 1
    for h in $(sb_drive_hosts); do items+=("$h" "$h"); done
    (( ${#items[@]} )) || { ui_msg "Restore" "No server backups on this Google Drive (folder server-manager/)."; return 1; }
    host=$(ui_menu "Restore" "Which server was it?" "${items[@]}") || return 1
    items=()
    for f in $(sb_drive_list "$host"); do items+=("$f" "$f"); done
    (( ${#items[@]} )) || { ui_msg "Restore" "No backups of $host on Drive."; return 1; }
    f=$(ui_menu "Restore" "Which backup? (newest first)" "${items[@]}") || return 1
    ui_info "Restore" "Downloading $f..."
    sb_drive_get "$host" "$f" "$tmp/$f" || { ui_msg "Restore" "Could not download $f from Drive."; return 1; }
    SB_PICKED="$tmp/$f"
}

sb_restore_flow() {
    local tmp d file key old parts tags=() c c2 p out="" with_db=0 msg
    tmp=$(mktemp -d) || return 1; chmod 700 "$tmp"
    # shellcheck disable=SC2064
    trap "rm -rf '$tmp'" RETURN
    d=$tmp/open; mkdir -m 700 "$d"
    _sb_pick_file "$tmp" || return 0
    file=$SB_PICKED
    while :; do
        key=$(ui_password "Restore" "Backup key (the one you wrote down):") || return 0
        sb_open "$file" "$key" "$d" && break
        ui_msg "Restore" "Not opened: $SB_REASON"
    done
    old=$(sb_manifest "$d" HOST); parts=$(sb_manifest "$d" PARTS)
    msg="Backup of: $old
Made: $(sb_manifest "$d" DATE) with server-manager $(sb_manifest "$d" TOOL_VERSION)
OS: $(sb_manifest "$d" OS_ID) $(sb_manifest "$d" OS_VERSION)
Has: $parts"
    sb_os_differs "$d" && msg+="

This server runs a different OS version - most things still work."
    ui_yesno "Restore" "$msg

Go on?" || return 0
    if sb_server_in_use; then
        c=$(ui_input "Restore" "This server already has its own settings or databases.
Restored settings REPLACE this server's, and databases with the same name are replaced.
A copy of the current settings is kept first. Type yes to go on:") || return 0
        [[ $c == yes ]] || return 0
        p=$(sb_save_current) && out+="ok      current settings saved to $p"$'\n'
    fi
    c=yes
    if [[ $old != "$(hostname)" ]]; then
        ui_yesno "Restore" "Use the old name $old for this server (now $(hostname))?
Yes keeps Drive folders and Telegram messages as before." || c=no
    fi
    for p in $parts; do
        case $p in
            tool)     tags+=(tool "Settings of this tool - Alerts, Telegram, Drive, apps, DB" ON) ;;
            users)    tags+=(users "Users, their SSH keys and sudo" ON) ;;
            system)   tags+=(system "Time zone, swap, tuning, fail2ban, Docker log limit" ON) ;;
            firewall) tags+=(firewall "Firewall rules" ON) ;;
            db)       tags+=(db "Databases (installs PostgreSQL first)" ON) ;;
        esac
    done
    [[ " $parts " == *" tool "* && -f $d/tool/cloudflare.conf ]] && tags+=(tunnel "Start the Cloudflare tunnel" ON)
    c2=$(UI_NOTAGS=1 ui_checklist "Restore: parts" "What to put back on this server:" "${tags[@]}") || return 0
    c2=" $(tr '\n' ' ' <<<"$c2") "
    [[ $c2 == *" db "* ]] && with_db=1
    sb_restore_hostname "$d" "$c" >"$tmp/host.out"; out+=$(cat "$tmp/host.out")$'\n'   # keeps SB_HOST_TAKEN
    [[ $c2 == *" tool "* ]]     && out+=$(sb_restore_tool "$d" "$key" "$with_db")$'\n'
    [[ $c2 == *" users "* ]]    && out+=$(sb_restore_users "$d")$'\n'
    if [[ $c2 == *" system "* ]]; then
        sb_restore_system "$d" >"$tmp/system.out"; out+=$(cat "$tmp/system.out")$'\n'   # keeps SB_HELD_DAEMON_JSON
    fi
    [[ $c2 == *" firewall "* ]] && out+=$(sb_restore_firewall "$d")$'\n'
    if [[ $c2 == *" db "* ]]; then sb_restore_db "$d" >"$tmp/db.out"; out+=$(cat "$tmp/db.out")$'\n'; fi
    [[ $c2 == *" tunnel "* ]]   && out+=$(sb_restore_tunnel)$'\n'
    log "server backup: restored from $old ($(tr '\n' ' ' <<<"$c2"))"
    printf '%s' "$out" | ui_text "Restore"
    sb_todo_text "$out" | ui_text "What's left"
}
