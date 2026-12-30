# shellcheck shell=bash
# =============================================================================
#  45-database/backup.sh - pg_dump backups, local retention, schedule
#  A backup counts only when pg_dump exited 0, the file is not empty and
#  pg_restore can read it. Old copies are removed only for databases whose new
#  backup is good. One Telegram message per run.
# =============================================================================

DB_UNIT=server-manager-dbbackup
DB_UNIT_DIR=/etc/systemd/system
DB_CRON=/etc/cron.d/server-manager-dbbackup
DB_STAMP_RE='[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{4,6}'

# message on screen, or on stderr for the scheduled run (DB_QUIET=1)
_db_say() { if [[ -n ${DB_QUIET:-} ]]; then printf '%s: %s\n' "$1" "$2" >&2; else ui_msg "$1" "$2"; fi; }

# db_backup_one <db> [stamp]  - prints the backup file; 1 on failure (nothing left behind)
db_backup_one() {
    local d="$1" stamp="${2:-$(date +%F_%H%M%S)}" tmp out
    db_valid_name "$d" || return 1
    mkdir -p "$DB_BACKUP_DIR"; chmod 700 "$DB_BACKUP_DIR"
    tmp="$DB_BACKUP_DIR/.${d}_$stamp.tmp" out="$DB_BACKUP_DIR/${d}_$stamp.dump"
    if docker exec "$DB_CT" pg_dump -U postgres -Fc "$d" >"$tmp" 2>/dev/null \
       && [[ -s $tmp ]] \
       && docker exec -i "$DB_CT" pg_restore -f /dev/null <"$tmp" >/dev/null 2>&1; then   # reads it all
        chmod 600 "$tmp"; mv -f "$tmp" "$out"
        log "database: backup $d -> $out"
        printf '%s\n' "$out"; return 0
    fi
    rm -f "$tmp"
    log "FAIL database: backup $d"
    return 1
}

# db_trim_local <db>  - keeps the newest DB_KEEP_LOCAL backups of <db>
db_trim_local() {
    local f
    find "$DB_BACKUP_DIR" -maxdepth 1 -type f -regextype posix-extended \
        -regex ".*/${1}_${DB_STAMP_RE}\.dump" -printf '%f\n' | sort -r |
        tail -n +$(( DB_KEEP_LOCAL + 1 )) | while read -r f; do rm -f "$DB_BACKUP_DIR/$f"; done
}
_db_trim_roles() {
    local f
    find "$DB_BACKUP_DIR" -maxdepth 1 -type f -name '_roles_*.sql' -printf '%f\n' | sort -r |
        tail -n +$(( DB_KEEP_LOCAL + 1 )) | while read -r f; do rm -f "$DB_BACKUP_DIR/$f"; done
}

# db_backup_run [db]  - back up every database (or one); 0 only when all is well
# db_with_lock <cmd...>  - one backup / restore / delete at a time; 2 = another one runs.
# With DB_LOCK_WAIT (seconds, the scheduled backup) it waits that long, then fails loudly.
db_with_lock() {
    mkdir -p "$STATE_DIR"
    (
        if [[ -n ${DB_LOCK_WAIT:-} ]]; then
            flock -w "$DB_LOCK_WAIT" 9 || { _db_fail_run "could not get the Database lock (busy for over $(( DB_LOCK_WAIT / 60 )) min)"; exit 1; }
        else
            flock -n 9 || { _db_say "Database" "A backup is running (or a restore) - try again later."; exit 2; }
        fi
        "$@"
    ) 9>>"$STATE_DIR/db-backup.lock"
}

db_backup_run() { db_with_lock _db_backup_locked "$@"; }

_db_backup_locked() {
    local dbs d f stamp need free ok=() bad=() files=() size drive="not set up" msg rc=0
    stamp=$(date +%F_%H%M%S)
    mkdir -p "$DB_BACKUP_DIR"; chmod 700 "$DB_BACKUP_DIR"
    if ! db_installed || ! db_have_docker || [[ $(db_state) != healthy ]]; then
        _db_fail_run "PostgreSQL is not running"; return 1
    fi
    if [[ -n ${1:-} ]]; then dbs=$1
    else dbs=$(db_list_dbs 2>/dev/null) || { _db_fail_run "could not list the databases"; return 1; }; fi
    dbs=$(db_without_test_copies <<<"$dbs")

    need=$(_db_need_bytes $dbs)
    free=$(df -PB1 "$DB_BACKUP_DIR" | awk 'NR == 2 {print $4}')
    if [[ $need =~ ^[0-9]+$ && $free =~ ^[0-9]+$ ]] && (( need > free )); then
        msg="not enough free disk on $DB_BACKUP_DIR ($(( free / 1048576 )) MB free, backup needs about $(( need / 1048576 )) MB)"
        _db_last "FAILED" "$msg"
        db_notify fail "Backup FAILED: $msg"
        _db_say "Backup" "Backup FAILED: $msg"
        return 1
    fi

    for d in $dbs; do
        if f=$(db_backup_one "$d" "$stamp"); then ok+=("$d"); files+=("$f"); else bad+=("$d"); fi
    done
    if docker exec "$DB_CT" pg_dumpall -U postgres --globals-only >"$DB_BACKUP_DIR/_roles_$stamp.sql" 2>/dev/null; then
        chmod 600 "$DB_BACKUP_DIR/_roles_$stamp.sql"; files+=("$DB_BACKUP_DIR/_roles_$stamp.sql")
    else
        rm -f "$DB_BACKUP_DIR/_roles_$stamp.sql"
    fi
    for d in "${ok[@]}"; do db_trim_local "$d"; done
    (( ${#ok[@]} )) && _db_trim_roles

    if declare -F db_drive_ready >/dev/null && db_drive_ready; then
        if (( ${#files[@]} )) && db_drive_upload "${files[@]}"; then
            drive="OK"; db_drive_trim; db_drive_tidy
        else
            drive="FAILED${DB_DRIVE_ERROR:+: $DB_DRIVE_ERROR}"; rc=1
        fi
    fi
    size=$( (( ${#files[@]} )) && du -ch "${files[@]}" 2>/dev/null | tail -n1 | cut -f1)

    if (( ${#ok[@]} == 0 && ${#bad[@]} )); then
        msg="Backup FAILED: ${bad[*]}"
        _db_last "FAILED" "${bad[*]}"; db_notify fail "$msg"; rc=1
    elif (( ${#bad[@]} )); then
        msg="Backup PARTIAL: failed: ${bad[*]} - ${#ok[@]} ok, ${size:-0} - Google Drive $drive"
        _db_last "PARTIAL" "${#ok[@]} ok, failed: ${bad[*]}, Drive: $drive"; db_notify fail "$msg"; rc=1
    else
        msg="Backup OK: ${#ok[@]} database(s), ${size:-0} - Google Drive $drive"
        _db_last "OK" "${#ok[@]} database(s), ${size:-0}, Drive: $drive"
        if (( rc )); then db_notify fail "$msg"; else db_notify ok "$msg"; fi
    fi
    log "database: $msg"
    [[ -n ${DB_QUIET:-} ]] && echo "$msg"
    return $rc
}

# _db_need_bytes <db...>  - expected backup size: the last backup + 20%, or the
# database size when there is no backup yet (compressed dumps are smaller)
_db_need_bytes() {
    local d last s total=0
    for d in "$@"; do
        last=$(db_local_backups | grep -E "^${d}_${DB_STAMP_RE}\.dump$" | head -n1)
        if [[ -n $last ]]; then s=$(stat -c %s "$DB_BACKUP_DIR/$last"); s=$(( s + s / 5 ))
        else s=$(db_sql 2>/dev/null <<<"SELECT pg_database_size('$d');"); fi
        [[ $s =~ ^[0-9]+$ ]] && total=$(( total + s ))
    done
    echo "$total"
}

# db_local_backups  - backup files here, newest first (by the date in the name)
db_local_backups() {
    find "$DB_BACKUP_DIR" -maxdepth 1 -type f -name '*.dump' -printf '%f\n' 2>/dev/null |
        sed -nE "s/^(.+)_(${DB_STAMP_RE})\.dump$/\2 &/p" | sort -r | cut -d' ' -f2
}

_db_fail_run() { # reason
    _db_last "FAILED" "$1"; db_notify fail "Backup FAILED: $1"; log "FAIL database: backup: $1"
    _db_say "Backup" "Backup FAILED: $1"
}

_db_last() { echo "$(date '+%F %H:%M') $1 $2" >"$STATE_DIR/db-last-backup"; }

# --- schedule (same way as Alerts: systemd timer, cron without systemd) -------------
db_schedule_set() { # off | HH:MM
    local t="$1" self="$BASE_DIR/server-manager.sh"
    if has_systemd; then
        systemctl disable --now "$DB_UNIT.timer" >/dev/null 2>&1
        rm -f "$DB_UNIT_DIR/$DB_UNIT.timer" "$DB_UNIT_DIR/$DB_UNIT.service"
    fi
    rm -f "$DB_CRON"
    if [[ $t != off ]]; then
        [[ $t =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || return 1
        if has_systemd; then
            cat >"$DB_UNIT_DIR/$DB_UNIT.service" <<EOF
# Created by server-manager (Database). Change it from the menu: Database.
[Unit]
Description=server-manager - PostgreSQL backup
After=docker.service network-online.target

[Service]
Type=oneshot
ExecStart=/bin/bash "$self" --db-backup
Nice=10
EOF
            cat >"$DB_UNIT_DIR/$DB_UNIT.timer" <<EOF
# Created by server-manager (Database)
[Unit]
Description=server-manager PostgreSQL backup daily at $t

[Timer]
OnCalendar=*-*-* $t:00
Persistent=true

[Install]
WantedBy=timers.target
EOF
            systemctl daemon-reload
            if ! systemctl enable --now "$DB_UNIT.timer" >/dev/null 2>&1; then
                rm -f -- "${DB_UNIT_DIR:?}/${DB_UNIT:?}.timer" "${DB_UNIT_DIR:?}/${DB_UNIT:?}.service"
                systemctl daemon-reload
                DB_SCHEDULE=off; db_save; log "FAIL database: backup schedule $t"; return 1
            fi
        else
            echo "${t#*:} ${t%:*} * * * root /bin/bash \"$self\" --db-backup >/dev/null 2>&1" >"$DB_CRON"
        fi
    fi
    has_systemd && systemctl daemon-reload
    DB_SCHEDULE=$t; db_save
    log "database: backup schedule $t"
}

# --db-backup (timer): no screen
db_backup_cli() { DB_QUIET=1 DB_LOCK_WAIT=${DB_LOCK_WAIT:-3600}; db_load; db_backup_run; }
