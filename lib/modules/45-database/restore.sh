# shellcheck shell=bash
# =============================================================================
#  45-database/restore.sh - restore a backup into a database
#  The database being replaced is always backed up first: if that backup fails,
#  nothing is changed. A missing owner role (new server) is created.
# =============================================================================

# db_dump_owner <file>  - the role that owns most objects in the dump (or postgres)
db_dump_owner() {
    local o
    o=$(docker exec -i "$DB_CT" pg_restore --list <"$1" 2>/dev/null |
        awk '!/^;/ && NF > 5 {print $NF}' | sort | uniq -c | sort -rn | awk 'NR == 1 {print $2}')
    if db_valid_name "$o"; then echo "$o"; else echo postgres; fi
}

# db_restore <dumpfile> <target_db>
# Restores into <target>_restoring; only when that worked is the old database
# (backed up first) replaced, so a failed restore leaves it unchanged.
db_restore() { db_with_lock _db_restore_locked "$@"; }

_db_restore_locked() {
    local f="$1" d="$2" name owner p tmp errlog="$STATE_DIR/db-restore.log"
    name=${f##*/}
    tmp="${d:0:50}_restoring"
    db_valid_name "$d" || { ui_msg "Restore" "Database names use small letters, digits and _."; return 1; }
    [[ -s $f ]] || { ui_msg "Restore" "Backup file not found: $f"; return 1; }
    owner=$(db_dump_owner "$f")

    if db_db_exists "$d"; then
        ui_info "Restore" "Backing up $d first..."
        if ! db_backup_one "$d" >/dev/null; then
            db_notify fail "Restore FAILED: $d - could not back it up first"
            ui_msg "Restore" "Could not back up $d first - nothing changed."
            return 1
        fi
    fi
    db_db_exists "$tmp" && db_drop_db "$tmp"        # left over from an earlier try

    if [[ $owner != postgres ]] && ! db_user_exists "$owner"; then
        p=$(db_new_password)
        if db_sql >/dev/null 2>&1 <<<"CREATE ROLE $owner LOGIN PASSWORD '$p';"; then
            db_creds_set "$owner" "$d" "$p"
            log "database: restore created user $owner"
            ui_text "Restore" <<<"The backup belongs to user '$owner', who did not exist here. It was created:
  user $owner   password $p
(saved - see DB users > Show connection info)"
        else
            owner=postgres
        fi
    fi

    ui_info "Restore" "Restoring $name into $d..."
    if db_sql >/dev/null 2>&1 <<<"CREATE DATABASE $tmp OWNER $owner;" \
       && docker exec -i "$DB_CT" pg_restore -U postgres --no-owner --no-privileges --role="$owner" -d "$tmp" \
              <"$f" >/dev/null 2>"$errlog"; then
        if { ! db_db_exists "$d" || db_drop_db "$d"; } \
           && db_sql >/dev/null 2>&1 <<<"ALTER DATABASE $tmp RENAME TO $d;"; then
            log "database: restored $name into $d"
            db_notify ok "Restore OK: $name into $d"
            return 0
        fi
        log "FAIL database: restore $name - could not swap $tmp into $d"
        db_notify fail "Restore FAILED: $d - could not replace it (the restored data is in $tmp)"
        ui_msg "Restore" "The backup was restored into $tmp, but $d could not be replaced
(is an app still connected?). Stop the apps and try again."
        return 1
    fi
    db_db_exists "$tmp" && db_drop_db "$tmp"
    log "FAIL database: restore $name into $d"
    db_notify fail "Restore FAILED: $d - $name could not be restored"
    { echo "Restoring $name failed. Database $d is unchanged."
      echo; echo "Last lines from pg_restore ($errlog):"; tail -n 15 "$errlog" 2>/dev/null; } | ui_text "Restore"
    return 1
}

# db_restore_from_drive <name> <target_db>  - downloads (if not here yet), then restores
db_restore_from_drive() {
    local f="$DB_BACKUP_DIR/$1"
    mkdir -p "$DB_BACKUP_DIR"; chmod 700 "$DB_BACKUP_DIR"
    if [[ ! -s $f ]]; then
        ui_info "Restore" "Downloading $1 from Google Drive..."
        ( umask 077; db_drive_get "$1" "$f" ) || { rm -f "$f"; ui_msg "Restore" "Could not download $1 from Google Drive."; return 1; }
        chmod 600 "$f"
    fi
    db_restore "$f" "$2"
}
