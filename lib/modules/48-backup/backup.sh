# shellcheck shell=bash
# =============================================================================
#  48-backup/backup.sh - one encrypted file per backup: collect, tar, gpg, keep N
#  here, copy to Google Drive and keep N there; the schedule; the --server-backup run
# =============================================================================

SB_NAME_RE='server-.+-[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{4}\.tar\.gz\.gpg'

# message on screen, or on stderr for the scheduled run (SB_QUIET=1)
_sb_say() { if [[ -n ${SB_QUIET:-} ]]; then printf '%s: %s\n' "$1" "$2" >&2; else ui_msg "$1" "$2"; fi; }

sb_file_name() { printf 'server-%s-%s.tar.gz.gpg' "$(hostname)" "$(date +%F_%H%M)"; }
sb_drive_dir() { printf 'server-manager/%s/server' "${1:-$(hostname)}"; }

# _sb_newest_first  - file names on stdin, newest first (by the date in the name)
_sb_newest_first() {
    grep -Ex "$SB_NAME_RE" | sed -E 's/^(.*)-([0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{4})\.tar\.gz\.gpg$/\2 &/' |
        sort -r | cut -d' ' -f2
}

sb_local_list() { [[ -d $SB_DIR ]] && ls -1 "$SB_DIR" 2>/dev/null | _sb_newest_first; }

# sb_drive_list [host]  - that host's backups on Drive, newest first
sb_drive_list() { db_rclone lsf --format p --files-only "gdrive:$(sb_drive_dir "${1:-}")" 2>/dev/null | _sb_newest_first; }

# sb_drive_hosts  - server names that have backups on Drive
sb_drive_hosts() {
    local h
    db_rclone lsf --format p --dirs-only "gdrive:server-manager" 2>/dev/null | sed 's|/$||' |
        while read -r h; do
            [[ -n $(db_rclone lsf --format p --dirs-only "gdrive:server-manager/$h" 2>/dev/null | grep -x 'server/') ]] && echo "$h"
        done
}

_sb_trim_local() {
    local f
    sb_local_list | tail -n +$(( SB_KEEP_LOCAL + 1 )) | while read -r f; do rm -f "$SB_DIR/$f"; done
}

_sb_trim_drive() {
    local f
    sb_drive_list | tail -n +$(( SB_KEEP_DRIVE + 1 )) |
        while read -r f; do db_rclone deletefile --drive-use-trash=false "gdrive:$(sb_drive_dir)/$f" >/dev/null 2>&1; done
}

# _sb_upload <file>  - copy + size check (like db_drive_upload); SB_DRIVE_ERROR on failure
_sb_upload() {
    local f=$1 name=${1##*/} dir want got
    dir=$(sb_drive_dir); SB_DRIVE_ERROR=""
    db_rclone copy "$f" "gdrive:$dir" >/dev/null 2>&1 || { SB_DRIVE_ERROR="could not copy $name"; return 1; }
    want=$(stat -c %s "$f")
    got=$(db_rclone lsf --format sp "gdrive:$dir/$name" 2>/dev/null | head -n1 | cut -d';' -f1)
    [[ $got == "$want" ]] || { SB_DRIVE_ERROR="$name is not complete on Drive"; return 1; }
}

_sb_last() { mkdir -p "$STATE_DIR"; echo "$(date '+%F %H:%M') $1" >"$STATE_DIR/server-last-backup"; }

_sb_fail() {
    _sb_last "FAILED $1"
    db_notify fail "Server backup FAILED: $1"
    log "FAIL server backup: $1"
    _sb_say "Server backup" "Server backup FAILED: $1"
    return 1
}

# sb_backup_run  - 0 OK, 1 FAILED or PARTIAL, 2 another run holds the lock
sb_backup_run() {
    mkdir -p "$STATE_DIR"
    (
        flock -n 9 || { _sb_say "Server backup" "A server backup is running - try again later."; exit 2; }
        _sb_backup_locked
    ) 9>>"$STATE_DIR/server-backup.lock"
}

_sb_backup_locked() {
    local work name out last need free size drive="not connected" rc=0 msg
    sb_key_have || { _sb_fail "no backup key yet - open Server backup once"; return 1; }
    sb_need_gpg || { _sb_fail "gpg could not be installed (apt-get install gnupg)"; return 1; }
    mkdir -p "$SB_DIR"; chmod 700 "$SB_DIR"
    last=$(sb_local_list | head -n1)
    need=$(( 50 * 1048576 ))
    [[ -n $last ]] && (( $(stat -c %s "$SB_DIR/$last") * 2 > need )) && need=$(( $(stat -c %s "$SB_DIR/$last") * 2 ))
    free=$(df -PB1 "$SB_DIR" | awk 'NR == 2 {print $4}')
    if [[ $free =~ ^[0-9]+$ ]] && (( free < need )); then
        _sb_fail "not enough free disk on $SB_DIR ($(( free / 1048576 )) MB free, needs about $(( need / 1048576 )) MB)"
        return 1
    fi

    work=$(mktemp -d "$SB_DIR/.work.XXXXXX") || { _sb_fail "could not make a work folder in $SB_DIR"; return 1; }
    chmod 700 "$work"
    # shellcheck disable=SC2064
    trap "rm -rf '$work'" RETURN
    sb_collect "$work"

    name=$(sb_file_name); out="$SB_DIR/$name"
    if ! { tar -czf - -C "$work" . 2>/dev/null |
           gpg --batch --yes --quiet --pinentry-mode loopback --symmetric --cipher-algo AES256 \
               --passphrase-fd 3 -o "$out.part" 3<"$SB_KEY" 2>/dev/null; } || [[ ! -s $out.part ]]; then
        rm -f "$out.part"; _sb_fail "could not write the encrypted file (disk full?)"; return 1
    fi
    chmod 600 "$out.part"; mv -f "$out.part" "$out"
    _sb_trim_local
    size=$(du -h "$out" | cut -f1)

    if db_drive_ready; then
        if _sb_upload "$out"; then drive=OK; _sb_trim_drive
        else drive="FAILED: $SB_DRIVE_ERROR"; rc=1; fi
    fi

    if [[ -n $SB_DB_NOTE ]]; then
        msg="PARTIAL: no database dump ($SB_DB_NOTE) - $size, Drive: $drive"; rc=1
    elif (( rc )); then msg="FAILED $size made here, Drive: $drive"
    else msg="OK $size, Drive: $drive"; fi
    _sb_last "$msg"
    log "server backup: $msg ($name)"
    if (( rc )); then db_notify fail "Server backup $msg"; else db_notify ok "Server backup $msg"; fi
    [[ -n ${SB_QUIET:-} ]] && echo "Server backup $msg"
    return $rc
}

# sb_schedule_set off|HH:MM  - a daily systemd timer (cron when there is no systemd)
sb_schedule_set() {
    local t=$1 self="$BASE_DIR/server-manager.sh"
    [[ $t == off || $t =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || return 1
    if has_systemd; then
        systemctl disable --now "$SB_UNIT.timer" >/dev/null 2>&1
        rm -f "$SB_UNIT_DIR/$SB_UNIT.timer" "$SB_UNIT_DIR/$SB_UNIT.service"
    fi
    rm -f "$SB_CRON"
    if [[ $t != off ]]; then
        if has_systemd; then
            cat >"$SB_UNIT_DIR/$SB_UNIT.service" <<EOF
# Created by server-manager (Server backup). Change it from the menu: Server backup.
[Unit]
Description=server-manager - server backup
After=docker.service network-online.target

[Service]
Type=oneshot
ExecStart=/bin/bash "$self" --server-backup
Nice=10
EOF
            cat >"$SB_UNIT_DIR/$SB_UNIT.timer" <<EOF
# Created by server-manager (Server backup)
[Unit]
Description=server-manager server backup daily at $t

[Timer]
OnCalendar=*-*-* $t:00
Persistent=true

[Install]
WantedBy=timers.target
EOF
            systemctl daemon-reload
            if ! systemctl enable --now "$SB_UNIT.timer" >/dev/null 2>&1; then
                rm -f -- "${SB_UNIT_DIR:?}/$SB_UNIT.timer" "${SB_UNIT_DIR:?}/$SB_UNIT.service"
                systemctl daemon-reload
                SB_SCHEDULE=off; sb_save; log "FAIL server backup: schedule $t"; return 1
            fi
        else
            echo "${t#*:} ${t%:*} * * * root /bin/bash \"$self\" --server-backup >/dev/null 2>&1" >"$SB_CRON"
        fi
    fi
    has_systemd && systemctl daemon-reload
    SB_SCHEDULE=$t; sb_save
    log "server backup: schedule $t"
}

# --server-backup (timer): no screen
sb_backup_cli() { SB_QUIET=1; sb_load; sb_backup_run; }
