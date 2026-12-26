# shellcheck shell=bash
# =============================================================================
#  48-backup/restore.sh - put each part of an opened backup back, through the
#  tool's own functions. Every step prints one line per thing:
#    "ok      <what>" / "skipped <what> - <why>" / "FAILED  <what> - <why>"
#  and goes on after a failure. Nothing on this server is deleted.
# =============================================================================

SB_HOST_TAKEN=${SB_HOST_TAKEN:-yes}     # yes = this server took the backup's hostname

_sb_ok()   { printf 'ok      %s\n' "$1"; }
_sb_skip() { printf 'skipped %s - %s\n' "$1" "$2"; }
_sb_bad()  { printf 'FAILED  %s - %s\n' "$1" "$2"; SB_STEP_RC=1; }

_sb_valid_host() { [[ $1 =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$ && ${#1} -le 253 ]]; }

# sb_server_in_use  - this server already has its own settings or a database
sb_server_in_use() {
    [[ -n $(find "$CONF_DIR" -mindepth 1 -maxdepth 1 ! -name rclone.conf ! -name backup.key ! -name backup.conf \
            -print -quit 2>/dev/null) ]] && return 0
    [[ -n $(find "$DB_DATA" -mindepth 1 -print -quit 2>/dev/null) ]]
}

# sb_save_current  - this server's settings as they are now; prints the file
sb_save_current() {
    local f="$SB_SAVE_DIR/before-restore-$(date +%F_%H%M%S).tar.gz"
    mkdir -p "$SB_SAVE_DIR"; chmod 700 "$SB_SAVE_DIR"
    ( umask 077; tar -czf "$f" -C "$CONF_DIR" . 2>/dev/null ) || return 1
    chmod 600 "$f"; printf '%s\n' "$f"
}

# sb_restore_hostname <dir> yes|no  - yes: this server takes the backup's name
sb_restore_hostname() {
    local old; old=$(sb_manifest "$1" HOST)
    if [[ $2 != yes ]]; then SB_HOST_TAKEN=no; _sb_skip "hostname" "kept $(hostname)"; return 0; fi
    SB_HOST_TAKEN=yes
    [[ $old == "$(hostname)" ]] && { _sb_ok "hostname $old (already)"; return 0; }
    _sb_valid_host "$old" || { _sb_bad "hostname" "the backup's name '$old' is not valid"; return 1; }
    if hostname_set "$old"; then _sb_ok "hostname $old"; else _sb_bad "hostname $old" "could not set it"; fi
}

# sb_restore_tool <dir> <key> <with_db 0|1>
sb_restore_tool() {
    local d=$1 key with_db=$3 keep="" f old new
    SB_STEP_RC=0
    key=$(sb_key_norm "$2")
    [[ -d $d/tool ]] || { _sb_skip "settings of this tool" "not in the backup"; return 0; }
    mkdir -p "$CONF_DIR"; chmod 700 "$CONF_DIR"
    if db_drive_ready; then keep=$(mktemp); cp -p "$DB_RCLONE_CONF" "$keep"; fi
    for f in "$d"/tool/* "$d"/tool/.[!.]*; do
        [[ -e $f ]] || continue
        [[ ${f##*/} == postgres && $with_db != 1 ]] && continue
        [[ ${f##*/} == backup.key ]] && continue
        cp -a "$f" "$CONF_DIR/" || _sb_bad "settings: ${f##*/}" "could not copy"
    done
    if [[ -n $keep ]]; then cp -p "$keep" "$DB_RCLONE_CONF"; rm -f "$keep"; fi
    find "$CONF_DIR" -type d -exec chmod 700 {} + ; find "$CONF_DIR" -type f -exec chmod 600 {} +
    ( umask 077; printf '%s\n' "$key" >"$SB_KEY" ); chmod 600 "$SB_KEY"
    if [[ -f $d/state/deploy-history.log ]]; then mkdir -p "$STATE_DIR"; cp -p "$d/state/deploy-history.log" "$STATE_DIR/"; fi
    _sb_ok "settings of this tool"

    old=$(sb_manifest "$d" HOST); new=$(hostname)
    if [[ $SB_HOST_TAKEN == no && $old != "$new" && -f $DB_CONF ]]; then
        sed -i "s|^DB_DRIVE_DIR=server-manager/$old/|DB_DRIVE_DIR=server-manager/$new/|" "$DB_CONF"
        _sb_ok "Database Drive folder now server-manager/$new/postgres"
    fi

    # timers the restored settings ask for
    if [[ $(sb_manifest "$d" ALERTS) == on ]]; then
        if alerts_enable >/dev/null 2>&1; then _sb_ok "Alerts on"; else _sb_bad "Alerts" "could not turn them on"; fi
    fi
    if [[ $with_db == 1 && -f $DB_CONF ]]; then
        db_load
        if [[ $DB_SCHEDULE != off ]]; then
            if db_schedule_set "$DB_SCHEDULE" >/dev/null 2>&1; then _sb_ok "Database backup daily at $DB_SCHEDULE"
            else _sb_bad "Database backup schedule" "could not set $DB_SCHEDULE"; fi
        fi
    fi
    sb_load
    if [[ $SB_SCHEDULE != off ]]; then
        if sb_schedule_set "$SB_SCHEDULE" >/dev/null 2>&1; then _sb_ok "Server backup daily at $SB_SCHEDULE"
        else _sb_bad "Server backup schedule" "could not set $SB_SCHEDULE"; fi
    fi
    return $SB_STEP_RC
}
