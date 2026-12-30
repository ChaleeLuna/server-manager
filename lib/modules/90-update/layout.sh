# shellcheck shell=bash
# =============================================================================
#  90-update/layout.sh - moves an older server's folders to /opt: the tool, the apps'
#  releases, the PostgreSQL data. Each move is a rename, checked, taken back when it
#  fails, and leaves a link in the old place.
# =============================================================================

LY_TOOL=/opt/server-manager
LY_BIN=/usr/local/bin/server-manager

_ly_same_disk() { [[ $(stat -c %d "$1" 2>/dev/null) == "$(stat -c %d "$2" 2>/dev/null)" ]]; }
_ly_free() { [[ ! -e $1 && ! -L $1 ]] || { [[ -d $1 && ! -L $1 ]] && rmdir "$1" 2>/dev/null; }; }   # nothing there, or an empty folder

# _ly_swap <old> <new>  - moves the folder and leaves a link; 1 + LY_ERROR, nothing changed
_ly_swap() {
    LY_ERROR=""
    mkdir -p "$(dirname "$2")" || { LY_ERROR="Could not create $(dirname "$2")."; return 1; }
    _ly_free "$2" || { LY_ERROR="$2 already exists."; return 1; }
    _ly_same_disk "$1" "$(dirname "$2")" || { LY_ERROR="$1 and $(dirname "$2") are on different disks - this is not done automatically."; return 1; }
    mv -T "$1" "$2" || { LY_ERROR="Could not move $1."; return 1; }
    if ! ln -s "$2" "$1"; then mv -T "$2" "$1"; LY_ERROR="Could not leave a link in $1."; return 1; fi
}
_ly_unswap() { [[ -L $1 ]] && rm -f "$1" && mv -T "$2" "$1"; }

layout_text() {
    {
        printf 'WHAT\tNOW\tSTATE\n'
        printf 'This tool\t%s\t%s\n' "$BASE_DIR" "$(_ly_state "$BASE_DIR" "$LY_TOOL")"
        printf 'Apps\t%s\t%s\n' "$DP_SRV" "$(_ly_state "$DP_SRV" "$DP_SRV_NEW")"
        printf 'PostgreSQL data\t%s\t%s\n' "$DB_DATA" "$(_ly_state "$DB_DATA" "$DB_DATA_NEW")"
        printf 'GitHub runners\t%s\t%s\n' "$DP_RUNNER_DIR" "in /opt"
        printf 'Settings, passwords\t%s\t%s\n' "$CONF_DIR" "stays"
        printf 'Backups\t%s\t%s\n' "$(dirname "$DB_BACKUP_DIR")" "stays"
    } | table 2 24
}
_ly_state() { if [[ $1 != "$2" ]]; then echo "can move to $2"; elif [[ -d $1 ]]; then echo "in /opt"; else echo "not used yet"; fi; }

layout_menu() {
    local c items
    while :; do
        items=(show "Show - where everything is now (only shows)")
        [[ $BASE_DIR == "$LY_TOOL" ]] || items+=(tool "Move this tool to $LY_TOOL")
        [[ $DP_SRV == "$DP_SRV_NEW" ]] || items+=(apps "Move the apps to $DP_SRV_NEW")
        [[ $DB_DATA == "$DB_DATA_NEW" ]] || items+=(db "Move the PostgreSQL data - it stops for a moment")
        c=$(UI_NOTAGS=1 ui_menu "Folders" "$( (( ${#items[@]} > 2 )) && echo "Some folders are not in /opt yet." || echo "Everything is in /opt.")" "${items[@]}") || return
        case $c in
            show) layout_text | ui_text "Folders" ;;
            tool) layout_move_tool ;;
            apps) layout_move_apps ;;
            db)   layout_move_db ;;
        esac
    done
}

# ---- apps ----------------------------------------------------------------------------------
layout_move_apps() {
    local t="Move the apps" a l busy="" old=$DP_SRV
    ui_yesno "$t" "Move $old to $DP_SRV_NEW?

The apps keep running. $old becomes a link to the new place." || return
    for a in $(dp_list_apps); do
        ( flock -n 9 ) 9>>"$STATE_DIR/deploy-$a.lock" || busy+=" $a"
    done
    [[ -z $busy ]] || { ui_msg "$t" "A deploy is running:$busy. Try again when it is done."; return 1; }
    _ly_swap "$old" "$DP_SRV_NEW" || { ui_msg "$t" "$LY_ERROR
Nothing was changed."; return 1; }
    DP_SRV=$DP_SRV_NEW
    for l in "$DP_SRV"/*/current; do
        [[ -L $l ]] && ln -sfn "${l%/current}/releases/$(basename "$(readlink "$l")")" "$l"
    done
    log "folders: apps moved from $old to $DP_SRV"
    ui_msg "$t" "Done. The apps are in $DP_SRV."
}

# ---- PostgreSQL ----------------------------------------------------------------------------
_ly_db_names() { db_sql <<<"SELECT datname FROM pg_database ORDER BY 1;" 2>/dev/null; }

layout_move_db() {
    local t="Move the PostgreSQL data"
    db_load; db_need_running || return 1
    ui_yesno "$t" "Move $DB_DATA to $DB_DATA_NEW?

A backup of every database is made first. Then PostgreSQL stops, moves and
starts again: your apps have no database for about a minute." || return
    ui_info "$t" "Backing up first..."
    db_backup_run || { ui_msg "$t" "The backup failed, so nothing was moved."; return 1; }
    ui_info "$t" "Moving..."
    if db_with_lock _ly_db_move; then
        DB_DATA=$(in_opt "$DB_DATA_NEW" "$DB_DATA_OLD")
        ui_msg "$t" "Done. PostgreSQL runs with its data in $DB_DATA."
    else
        ui_msg "$t" "The data was not moved: $(cat "$STATE_DIR/folders-error" 2>/dev/null || echo "the database is busy")
PostgreSQL is $(db_state || echo stopped), with its data in $DB_DATA."
        return 1
    fi
}

_ly_db_fail() { echo "$1" >"$STATE_DIR/folders-error"; log "FAIL folders: database: $1"; return 1; }

# runs under the Database lock, in a shell of its own
_ly_db_move() {
    local old=$DB_DATA before why=""
    rm -f "$STATE_DIR/folders-error"
    before=$(_ly_db_names); [[ -n $before ]] || { _ly_db_fail "the list of databases could not be read"; return 1; }
    db_compose stop >/dev/null 2>&1
    if [[ $(docker inspect -f '{{.State.Running}}' "$DB_CT" 2>/dev/null) != false ]]; then
        db_compose up -d >/dev/null 2>&1; _ly_db_fail "PostgreSQL did not stop"; return 1
    fi
    if ! _ly_swap "$old" "$DB_DATA_NEW"; then
        db_compose up -d >/dev/null 2>&1; db_wait_healthy; _ly_db_fail "$LY_ERROR"; return 1
    fi
    cp -p "$DB_COMPOSE" "$DB_COMPOSE.before-move"
    DB_DATA=$DB_DATA_NEW; db_compose_text >"$DB_COMPOSE"
    if ! db_compose up -d >/dev/null 2>&1 || ! db_wait_healthy; then why="PostgreSQL did not start in the new place"
    elif [[ $(_ly_db_names) != "$before" ]]; then why="not every database was there in the new place"; fi
    if [[ -z $why ]]; then
        rm -f "$DB_COMPOSE.before-move"; docker_unmark_stopped "$DB_CT"
        log "folders: PostgreSQL data moved from $old to $DB_DATA"; return 0
    fi
    db_compose stop >/dev/null 2>&1
    mv -f "$DB_COMPOSE.before-move" "$DB_COMPOSE"
    _ly_unswap "$old" "$DB_DATA_NEW" || why+="; it could not be moved back - the data is in $DB_DATA_NEW"
    db_compose up -d >/dev/null 2>&1; db_wait_healthy
    _ly_db_fail "$why"
}

# ---- this tool -----------------------------------------------------------------------------
layout_move_tool() {
    local t="Move this tool" other old=$BASE_DIR new="$LY_TOOL"
    if [[ -e $old/.git ]]; then ui_msg "$t" "This is a development copy (git) in $old - it is not moved."; return 1; fi
    if other=$(selfupdate_foreign_entry); then ui_msg "$t" "$old also holds '$other', which is not part of $APP. Move that away first."; return 1; fi
    [[ ! -e $new && ! -L $new ]] || { ui_msg "$t" "$new already exists. Look what it is, and remove it first."; return 1; }
    ui_yesno "$t" "Move $APP from $old to $new?

Only root can change it there. Timers, sudo rules and the website are set to the
new place. $old becomes a link: GitHub workflows may still name it." || return
    ui_info "$t" "Moving..."
    if ! _ly_tool_move "$old" "$new"; then ui_msg "$t" "$LY_ERROR
Nothing was changed."; return 1; fi
    local bad; bad=$(layout_refresh)
    log "folders: tool moved from $old to $new"
    ui_msg "$t" "Done. $APP is in $new. Start it with:  sudo server-manager${bad:+

These could not be set to the new place (they still work through the link): $bad}

Do not delete the link $old. $APP restarts now."
    selfupdate_restart
}

# _ly_tool_move <old> <new>  - copy, check, swap; the previous version comes along
_ly_tool_move() {
    local old=$1 new=$2 tmp; tmp="$(dirname "$2")/.$(basename "$2")-new"
    LY_ERROR=""; rm -rf "$tmp"
    if ! mkdir -p "$(dirname "$new")" || ! cp -a "$old" "$tmp" || ! diff -rq "$old" "$tmp" >/dev/null; then
        rm -rf "$tmp"; LY_ERROR="Could not copy the tool to $(dirname "$new")."; return 1
    fi
    _ly_root_only "$tmp"
    mv -T "$old" "$old.moved" || { rm -rf "$tmp"; LY_ERROR="Could not move $old aside."; return 1; }
    if ! mv -T "$tmp" "$new" || ! ln -s "$new" "$old"; then
        rm -rf "$tmp" "$new"; mv -T "$old.moved" "$old"; LY_ERROR="Could not put the tool in $new."; return 1
    fi
    rm -rf "$old.moved"
    if [[ -d $old.prev && ! -e $new.prev ]] && cp -a "$old.prev" "$new.prev"; then _ly_root_only "$new.prev"; rm -rf "$old.prev"; fi
    mkdir -p "$STATE_DIR"; echo "$old" >>"$TOOL_OLD_DIRS"
    BASE_DIR=$new; export SM_BASE_DIR=$new
    layout_command
}
_ly_root_only() { chown -R root:root "$1"; chmod -R go-w "$1"; }

# layout_command  - "server-manager" starts the tool; another program of that name is kept
layout_command() {
    [[ ! -e $LY_BIN || -L $LY_BIN ]] && mkdir -p "$(dirname "$LY_BIN")" && ln -sfn "$LY_TOOL/server-manager.sh" "$LY_BIN"
}

# layout_refresh  - everything that names the tool's folder, for BASE_DIR; prints what failed
layout_refresh() {
    local bad=() u apps
    if [[ -f $DP_SUDOERS ]]; then dp_sudoers_install || bad+=("GitHub runner sudo rule"); fi
    while IFS=: read -r u _; do
        is_deploy_user "$u" || continue
        apps=$(du_apps "$u"); [[ -n $apps ]] || continue
        # shellcheck disable=SC2086
        du_setup >/dev/null && sudo_write "$u" "$(du_rule $apps)" >/dev/null || bad+=("deploy user $u")
    done < <(getent passwd)
    if alerts_enabled; then alerts_load; alerts_enable >/dev/null || bad+=("alerts timer"); fi
    db_load; if [[ $DB_SCHEDULE != off ]]; then db_schedule_set "$DB_SCHEDULE" >/dev/null || bad+=("database backup timer"); fi
    sb_load; if [[ $SB_SCHEDULE != off ]]; then sb_schedule_set "$SB_SCHEDULE" >/dev/null || bad+=("server backup timer"); fi
    if wb_enabled && wb_load; then _wb_units_write && wb_restart || bad+=("website"); fi
    local IFS=,; echo "${bad[*]}"
}
