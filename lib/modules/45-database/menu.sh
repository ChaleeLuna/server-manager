# shellcheck shell=bash
# =============================================================================
#  45-database/menu.sh - the Database menu and its sub-menus
# =============================================================================

db_menu() {
    local c items last
    while :; do
        db_load
        last=$(cat "$STATE_DIR/db-last-backup" 2>/dev/null || echo never)
        if ! db_installed; then
            c=$(UI_NOTAGS=1 ui_menu "Database" "PostgreSQL is not installed yet. It runs in Docker; apps in docker
compose connect to it over the network $DB_NET. Start with: Install PostgreSQL" \
                install "Install PostgreSQL - in Docker, local port only" \
                help    "Help - how the database, backups and Drive work") || return
            case $c in
                install) db_install ;;
                help)    db_help ;;
            esac
            continue
        fi
        c=$(UI_NOTAGS=1 ui_menu "Database" "PostgreSQL: $(db_state || echo stopped)   $DB_IMAGE   port 127.0.0.1:$DB_PORT   data $(db_data_size)
Last backup: $last
Apps in docker compose: host $DB_CT, network $DB_NET" \
            status   "Status - databases, users, last backup (only shows)" \
            dbs      "Databases - create, list or delete a database" \
            users    "DB users - create, password, connection info" \
            backup   "Backup now - copy databases to this server and Drive" \
            restore  "Restore - put a backup back into a database" \
            schedule "Backup schedule - now: $DB_SCHEDULE" \
            drive    "Google Drive - $(db_drive_ready && echo connected || echo "not connected"), folder for backup copies" \
            psql     "Open psql - SQL prompt as the superuser (Ctrl+D returns)" \
            start    "Start - run PostgreSQL" \
            stop     "Stop - apps lose the database until Start" \
            restart  "Restart - stop and start it again now" \
            upgrade  "Upgrade - newer PostgreSQL in the same major version" \
            help     "Help - how the database, backups and Drive work") || return
        case $c in
            status)   db_need_running && db_status_text | ui_text "Database status" ;;
            dbs)      db_need_running && db_dbs_menu ;;
            users)    db_need_running && db_users_menu ;;
            backup)   db_need_running && db_backup_menu ;;
            restore)  db_need_running && db_restore_menu ;;
            schedule) db_schedule_menu ;;
            drive)    db_drive_menu ;;
            psql)     db_need_running && { clear; docker exec -it "$DB_CT" psql -U postgres; } ;;
            start)    db_start || ui_msg "Database" "PostgreSQL did not start. See: docker logs $DB_CT" ;;
            stop)     ui_yesno "Database" "Stop PostgreSQL? Apps using it stop working until Start." && { db_stop || ui_msg "Database" "PostgreSQL did not stop. See: docker logs $DB_CT"; } ;;
            restart)  db_restart || ui_msg "Database" "PostgreSQL did not come back. See: docker logs $DB_CT" ;;
            upgrade)  db_upgrade ;;
            help)     db_help ;;
        esac
    done
}

# pickers (tags are real names, so they stay shown)
db_pick_db() { # title text
    local items=() d
    for d in $(db_list_dbs); do items+=("$d" "database"); done
    (( ${#items[@]} )) || { ui_msg "$1" "There is no database yet. Use: Databases > Create a database."; return 1; }
    ui_menu "$1" "$2" "${items[@]}"
}
db_pick_user() { # title text
    local items=() u d p
    for u in $(db_list_users); do
        read -r d p <<<"$(db_creds_get "$u")"
        items+=("$u" "${d:+database $d}")
    done
    (( ${#items[@]} )) || { ui_msg "$1" "There is no DB user yet. Use: DB users > Create a user."; return 1; }
    ui_menu "$1" "$2" "${items[@]}"
}

# --- Databases ---------------------------------------------------------------------
db_dbs_menu() {
    local c d
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "Databases" "A database holds the tables of one app. Give each app its own." \
            list   "List databases - with their size (only shows)" \
            create "Create a database - an empty one, owned by postgres" \
            delete "Delete a database - type its name; a backup is made first") || return
        case $c in
            list)   db_status_text | ui_text "Databases" ;;
            create) d=$(ui_input "Create a database" "Name (small letters, digits, _), e.g. shop:") && db_create_db "$d" \
                        && ui_msg "Databases" "Database $d created. Give an app access with: DB users > Create a user." ;;
            delete) d=$(db_pick_db "Delete a database" "Which database?") && db_delete_db_confirm "$d" ;;
        esac
    done
}

# db_delete_db_confirm <db>  - type the name to confirm; backed up first
db_delete_db_confirm() {
    local d="$1" typed
    typed=$(ui_input "Delete $d" "This deletes database '$d' and all its data. A backup is made first.
Type the name of the database to confirm:") || return 1
    [[ $typed == "$d" ]] || { ui_msg "Delete" "The name did not match - nothing deleted."; return 1; }
    db_with_lock _db_delete_locked "$d"
}
_db_delete_locked() {
    local d="$1"
    ui_info "Delete" "Backing up $d first..."
    local f
    f=$(db_backup_one "$d") || { ui_msg "Delete" "The backup failed - nothing deleted."; return 1; }
    if db_drop_db "$d"; then ui_msg "Delete" "Database $d deleted. Its last backup: $f"; return 0; fi
    ui_msg "Delete" "Could not delete $d."; return 1
}

# _db_ask_user_db <new user>  - prints the database the user gets
_db_ask_user_db() {
    local u=$1 d items=()
    db_db_exists "$u" || items+=("$u" "a new database with the user's name (recommended)")
    for d in $(db_list_dbs); do items+=("$d" "exists - $u gets all rights on it"); done
    choose "Create a user" "Which database does $u use?" "" "Its database (created if it does not exist):" "${items[@]}"
}

# --- DB users ----------------------------------------------------------------------
db_users_menu() {
    local c u d p
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "DB users" "Each app should log in with its own user, who can use only its database." \
            create "Create a user - new password, with its own database" \
            info   "Show connection info - URL and lines for docker compose" \
            passwd "Change password - make a new one (the app needs it)" \
            delete "Delete a user - its objects go to postgres (asks first)") || return
        case $c in
            create)
                u=$(ui_input "Create a user" "User name (small letters, digits, _), e.g. shop:") || continue
                db_valid_name "$u" || { ui_msg "Create a user" "Names use small letters, digits and _ (start with a letter), not postgres/template0/template1."; continue; }
                d=$(_db_ask_user_db "$u") || continue
                p=$(db_create_user "$u" "$d") && db_conn_text "$u" | ui_text "Connection info: $u" ;;
            info)   u=$(db_pick_user "Show connection info" "Which user?") && db_conn_text "$u" | ui_text "Connection info: $u" ;;
            passwd) u=$(db_pick_user "Change password" "Which user?") \
                        && ui_yesno "Change password" "Make a new password for $u? Apps using the old one stop connecting until you update them." \
                        && p=$(db_set_password "$u") && db_conn_text "$u" | ui_text "Connection info: $u" ;;
            delete) u=$(db_pick_user "Delete a user" "Which user?") \
                        && ui_yesno "Delete a user" "Delete DB user $u? Tables it owns are given to postgres (not deleted)." \
                        && { db_drop_user "$u" && ui_msg "DB users" "User $u deleted." || ui_msg "DB users" "Could not delete $u."; } ;;
        esac
    done
}

# --- Backup ------------------------------------------------------------------------
db_backup_menu() {
    local c d
    c=$(UI_NOTAGS=1 ui_menu "Backup now" "Backups go to $DB_BACKUP_DIR$(db_drive_ready && echo " and Google Drive")." \
        all "All databases - and the user list" \
        one "One database - choose which") || return
    case $c in
        all) ui_info "Backup" "Backing up..."; db_backup_run; [[ $? == 2 ]] || ui_msg "Backup" "$(cat "$STATE_DIR/db-last-backup" 2>/dev/null)" ;;
        one) d=$(db_pick_db "Backup now" "Which database?") || return
             ui_info "Backup" "Backing up $d..."; db_backup_run "$d"; [[ $? == 2 ]] || ui_msg "Backup" "$(cat "$STATE_DIR/db-last-backup" 2>/dev/null)" ;;
    esac
}

# --- Restore -----------------------------------------------------------------------
db_dump_dbname() { sed -E "s/_${DB_STAMP_RE}\.dump$//" <<<"${1##*/}"; }

db_restore_menu() {
    local c f items=() name from=local target
    c=$(UI_NOTAGS=1 ui_menu "Restore" "Restore puts a backup back. The database it replaces is backed up first." \
        local "From this server - backups in $DB_BACKUP_DIR" \
        drive "From Google Drive - downloads the backup first") || return
    if [[ $c == local ]]; then
        while read -r f; do
            [[ -n $f ]] && items+=("$f" "$(du -h "$DB_BACKUP_DIR/$f" | cut -f1)")
        done < <(db_local_backups)
    else
        db_drive_ready || { ui_msg "Restore" "Google Drive is not connected. Use: Database > Google Drive."; return; }
        from=drive
        while read -r f; do [[ -n $f ]] && items+=("$f" "on Google Drive"); done < <(db_drive_list)
    fi
    (( ${#items[@]} )) || { ui_msg "Restore" "No backup found."; return; }
    name=$(ui_menu "Restore" "Newest first. Choose a backup:" "${items[@]}") || return
    c=$(UI_NOTAGS=1 ui_menu "Restore into" "Backup: $name" \
        same "Same name - replace $(db_dump_dbname "$name") (backed up first)" \
        new  "New name - restore next to it, to look before replacing") || return
    if [[ $c == same ]]; then target=$(db_dump_dbname "$name")
    else target=$(ui_input "Restore into" "Name of the new database:" "$(db_dump_dbname "$name")_restored") || return; fi
    db_valid_name "$target" || { ui_msg "Restore" "Names use small letters, digits and _ (start with a letter)."; return; }
    ui_yesno "Restore" "Restore $name into database '$target'?
$(db_db_exists "$target" && echo "'$target' exists: it is backed up first and replaced only if the
restore works. Apps using it are disconnected - stop them first.")" || return
    if [[ $from == drive ]]; then db_restore_from_drive "$name" "$target"; else db_restore "$DB_BACKUP_DIR/$name" "$target"; fi \
        && ui_msg "Restore" "Done: $name is now in database '$target'."
}

# --- Schedule ----------------------------------------------------------------------
db_schedule_menu() {
    local c t n
    c=$(UI_NOTAGS=1 ui_menu "Backup schedule" "Now: $DB_SCHEDULE   Keep: $DB_KEEP_LOCAL here, $DB_KEEP_DRIVE on Google Drive
Every run sends one Telegram message (when Alerts has Telegram connected)." \
        daily "Daily at 03:00 - recommended" \
        other "Other time - choose the hour and minute" \
        keep  "Keep counts - how many backups to keep here and on Drive" \
        off   "Off - no automatic backups") || return
    case $c in
        daily) db_schedule_set 03:00 && ui_msg "Backup schedule" "Backups run every day at 03:00." ;;
        other) t=$(choose_time "Backup schedule" "Every day at (server time $(date '+%H:%M %Z') now)" "${DB_SCHEDULE/off/03:00}") || return
               db_schedule_set "$t" && ui_msg "Backup schedule" "Backups run every day at $t." \
                   || ui_msg "Backup schedule" "Use a time like 03:00." ;;
        keep)  n=$(choose_num "Keep counts" "Backups to keep on this server (per database):" "$DB_KEEP_LOCAL" backups 3 7 14 30 60 90) || return
               if [[ $n =~ ^[0-9]{1,3}$ ]] && (( n >= 1 )); then DB_KEEP_LOCAL=$n; else ui_msg "Keep counts" "Use a number from 1 to 999 - kept $DB_KEEP_LOCAL."; fi
               n=$(choose_num "Keep counts" "Backups to keep on Google Drive (per database):" "$DB_KEEP_DRIVE" backups 7 14 30 60 90 180 365) || return
               if [[ $n =~ ^[0-9]{1,3}$ ]] && (( n >= 1 )); then DB_KEEP_DRIVE=$n; else ui_msg "Keep counts" "Use a number from 1 to 999 - kept $DB_KEEP_DRIVE."; fi
               db_save ;;
        off)   db_schedule_set off && ui_msg "Backup schedule" "Automatic backups are off." ;;
    esac
}

# --- Google Drive ------------------------------------------------------------------
db_drive_menu() {
    local c d
    while :; do
        db_load
        c=$(UI_NOTAGS=1 ui_menu "Google Drive" "Status: $(db_drive_ready && echo connected || echo "not connected")   Folder: $DB_DRIVE_DIR
Backups are copied here after each backup run (not encrypted)." \
            connect "Connect Google Drive - paste a token from your computer" \
            test    "Test - does Google Drive answer (only shows)" \
            folder  "Folder - where on Drive the backups go" \
            off     "Disconnect - stop copying to Drive (files there stay)") || return
        case $c in
            connect) db_drive_connect ;;
            test)    db_drive_test ;;
            folder)  d=$(ui_input "Folder" "Folder on Google Drive:" "$DB_DRIVE_DIR") || continue
                     if [[ $d =~ ^[A-Za-z0-9._/-]+$ ]]; then DB_DRIVE_DIR=$d; db_save; else ui_msg "Folder" "Use letters, digits, . _ - and /."; fi ;;
            off)     ui_yesno "Google Drive" "Disconnect Google Drive? Copies already there are kept." && db_drive_disconnect ;;
        esac
    done
}

# --- Upgrade -----------------------------------------------------------------------
# db_upgrade_to <image>  - only postgres images of the same major version
db_upgrade_to() {
    local img="$1" cur new curv newv re='^postgres:([0-9]+)([.][0-9]+)?(-[a-z0-9]+)?$'
    [[ $img =~ $re ]] || { ui_msg "Upgrade" "Use an image like postgres:17.4"; return 1; }
    new=${BASH_REMATCH[1]} newv=${BASH_REMATCH[3]}
    [[ $DB_IMAGE =~ $re ]] && cur=${BASH_REMATCH[1]} curv=${BASH_REMATCH[3]}
    if [[ $newv != "$curv" ]]; then
        ui_msg "Upgrade" "$img is a different kind of image than $DB_IMAGE (e.g. alpine vs debian).
The data folder may not be compatible. Nothing changed."
        return 1
    fi
    if [[ $new != "$cur" ]]; then
        ui_msg "Upgrade" "Moving from PostgreSQL $cur to $new needs dump and restore (the data files
are not compatible). See Help: UPGRADE. Nothing changed."
        return 1
    fi
    ui_info "Upgrade" "Downloading $img..."
    docker pull "$img" >/dev/null 2>&1 || { ui_msg "Upgrade" "Could not download $img (is the tag right?). Nothing changed."; return 1; }
    DB_IMAGE=$img; db_compose_text >"$DB_COMPOSE"; db_save
    ui_info "Upgrade" "Restarting with $img..."
    if db_compose pull >/dev/null 2>&1 && db_compose up -d >/dev/null 2>&1 && db_wait_healthy; then
        log "database: upgraded to $img"; db_notify ok "PostgreSQL upgraded to $img"; return 0
    fi
    log "FAIL database: upgrade to $img"
    ui_msg "Upgrade" "PostgreSQL did not come back after the upgrade. See: docker logs $DB_CT"
    return 1
}

# db_newer_images  - images on Docker Hub of the same major version and kind that are newer
# than DB_IMAGE, newest first; 1 when Docker Hub gave no list
db_newer_images() {
    local re='^postgres:([0-9]+)([.][0-9]+)?(-[a-z0-9]+)?$' major kind now tags v
    [[ $DB_IMAGE =~ $re ]] || return 1
    major=${BASH_REMATCH[1]} now=${BASH_REMATCH[2]#.} kind=${BASH_REMATCH[3]}
    tags=$(curl -fsS -m 15 "https://hub.docker.com/v2/repositories/library/postgres/tags?page_size=100&name=$major." 2>/dev/null |
        jq -r '.results[].name' 2>/dev/null) && [[ -n $tags ]] || return 1
    grep -E "^$major[.][0-9]+$kind\$" <<<"$tags" | sort -rV | while read -r v; do
        v=${v%"$kind"}; [[ -z $now ]] || (( 10#${v#*.} > 10#$now )) || continue
        echo "postgres:$v$kind"
    done
}

db_upgrade() {
    local img list items=()
    ui_info "Upgrade" "Looking for newer versions..."
    if list=$(db_newer_images); then
        if [[ -z $list ]]; then ui_msg "Upgrade" "$DB_IMAGE is the newest version of its kind. Nothing to do."; return; fi
        while read -r img; do items+=("$img" ""); done <<<"$list"
        items[1]="newest"
    fi
    img=$(choose "Upgrade" "Now: $DB_IMAGE. Newer images of the same major version:" "" \
        "Now: $DB_IMAGE. New image (same major version), e.g. $DB_IMAGE:" "${items[@]}") || return
    [[ -n $img ]] || return
    ui_yesno "Upgrade" "Back up first, then switch to $img? Apps lose the database for a moment." || return
    local rc; DB_QUIET=1 db_backup_run >/dev/null 2>&1; rc=$?    # quiet: no hidden boxes
    case $rc in
        0) ;;
        2) ui_msg "Upgrade" "A backup is running - try again later. Nothing changed."; return ;;
        *) ui_msg "Upgrade" "The backup failed ($(cat "$STATE_DIR/db-last-backup" 2>/dev/null)). Nothing changed."; return ;;
    esac
    db_upgrade_to "$img" && ui_msg "Upgrade" "PostgreSQL now runs $img."
}
