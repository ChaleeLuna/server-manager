# shellcheck shell=bash
# =============================================================================
#  45-database/drive.sh - copies of the backups on Google Drive (rclone)
#  The tool keeps its own rclone config ($DB_RCLONE_CONF, 600) with one remote,
#  "gdrive", so an admin's own rclone setup is never touched.
# =============================================================================

db_rclone() { rclone --config "$DB_RCLONE_CONF" "$@"; }

db_drive_ready() { [[ -f $DB_RCLONE_CONF ]] && grep -q '^\[gdrive\]' "$DB_RCLONE_CONF"; }

db_drive_install() {
    command -v rclone >/dev/null 2>&1 && return 0
    ui_yesno "Google Drive" "rclone (the program that talks to Google Drive) is not installed.
Install it now with the official script (https://rclone.org/install.sh)?" || return 1
    clear; echo "Installing rclone ..."
    if curl -fsSL https://rclone.org/install.sh | bash && command -v rclone >/dev/null 2>&1; then
        log "OK   rclone installed"; return 0
    fi
    log "FAIL rclone install"
    ui_msg "Google Drive" "rclone could not be installed. Try by hand:
  curl -fsSL https://rclone.org/install.sh | sudo bash"
    return 1
}

# the JSON that "rclone authorize drive" prints
db_drive_token_ok() { [[ $1 =~ ^\{.*\"access_token\".*\"refresh_token\".*\}$ ]]; }

db_drive_connect() {
    db_drive_install || return 1
    ui_msg "Connect Google Drive" "This server has no web browser, so Google is asked from your own computer:

  1. Install rclone on your computer:  https://rclone.org/downloads/
  2. Run:   rclone authorize \"drive\"
  3. A browser opens - log in to Google and allow access.
  4. rclone prints a line that starts with {\"access_token\": ...
     Copy that whole line (from { to }) and paste it in the next box."
    local tok
    tok=$(ui_input "Connect Google Drive" "Paste the token line ({\"access_token\": ... }):") || return 1
    tok=$(tr -d '\r\n' <<<"$tok")
    if ! db_drive_token_ok "$tok"; then
        ui_msg "Google Drive" "That is not the token line. It starts with {\"access_token\" and ends with }."
        return 1
    fi
    mkdir -p "$CONF_DIR"
    local new="$DB_RCLONE_CONF.new"          # tested first: a bad token never replaces a working one
    ( umask 077; printf '[gdrive]\ntype = drive\nscope = drive\ntoken = %s\n' "$tok" >"$new" )
    chmod 600 "$new"
    ui_info "Google Drive" "Testing the connection..."
    if rclone --config "$new" lsd gdrive: >/dev/null 2>&1; then
        mv -f "$new" "$DB_RCLONE_CONF"
        log "database: Google Drive connected"
        ui_msg "Google Drive" "Connected. Backups will be copied to:  $DB_DRIVE_DIR"
        return 0
    fi
    rm -f "$new"
    log "FAIL database: Google Drive test"
    ui_msg "Google Drive" "Google Drive did not answer with this token. Run rclone authorize \"drive\" again and paste the new line.$(db_drive_ready && echo "
The connection that worked before is kept.")"
    return 1
}

db_drive_test() {
    db_drive_ready || { ui_msg "Google Drive" "Not connected yet. Use: Connect Google Drive."; return 1; }
    if db_rclone lsd gdrive: >/dev/null 2>&1; then ui_msg "Google Drive" "Google Drive answers. Folder: $DB_DRIVE_DIR"
    else ui_msg "Google Drive" "Google Drive does not answer. Connect it again."; return 1; fi
}

db_drive_disconnect() { rm -f "$DB_RCLONE_CONF"; log "database: Google Drive disconnected"; }

# db_drive_upload <file...>  - copies, then checks each file is there with the same size
db_drive_upload() {
    local f name want got
    DB_DRIVE_ERROR=""
    for f in "$@"; do
        name=${f##*/}
        if ! db_rclone copy "$f" "gdrive:$DB_DRIVE_DIR" >/dev/null 2>&1; then
            DB_DRIVE_ERROR="could not copy $name"; log "FAIL database: drive copy $name"; return 1
        fi
        want=$(stat -c %s "$f")
        got=$(db_rclone lsf --format sp "gdrive:$DB_DRIVE_DIR/$name" 2>/dev/null | head -n1 | cut -d';' -f1)
        if [[ $got != "$want" ]]; then
            DB_DRIVE_ERROR="$name is not complete on Drive"; log "FAIL database: drive check $name"; return 1
        fi
    done
    log "database: copied $# file(s) to Google Drive"
    return 0
}

# db_drive_trim  - keeps the newest DB_KEEP_DRIVE copies of each database (and roles)
db_drive_trim() {
    local list key f
    list=$(db_rclone lsf --format p --files-only "gdrive:$DB_DRIVE_DIR" 2>/dev/null) || return 1
    for key in $(sed -nE "s/^(.+)_${DB_STAMP_RE}\.(dump|sql)$/\1/p" <<<"$list" | sort -u); do
        grep -E "^${key}_${DB_STAMP_RE}\.(dump|sql)$" <<<"$list" | sort -r | tail -n +$(( DB_KEEP_DRIVE + 1 )) |
            while read -r f; do db_rclone deletefile --drive-use-trash=false "gdrive:$DB_DRIVE_DIR/$f" >/dev/null 2>&1; done
    done
}

# for Restore
db_drive_list() {
    db_rclone lsf --format p --files-only "gdrive:$DB_DRIVE_DIR" 2>/dev/null |
        sed -nE "s/^(.+)_(${DB_STAMP_RE})\.dump$/\2 &/p" | sort -r | cut -d' ' -f2
}
db_drive_get()  { db_rclone copyto "gdrive:$DB_DRIVE_DIR/$1" "$2" >/dev/null 2>&1 && [[ -s $2 ]]; }
