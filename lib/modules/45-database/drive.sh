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

db_drive_id_ok()     { [[ $1 =~ ^[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com$ ]]; }
db_drive_secret_ok() { [[ $1 =~ ^[A-Za-z0-9_-]{10,100}$ ]]; }

# db_drive_why  - what rclone printed (stdin) -> one line that says what to do
db_drive_why() {
    local e; e=$(cat)
    case $e in
        *invalid_grant*)       echo "the Google login has ended - use Connect Google Drive again" ;;
        *unauthorized_client*|*invalid_client*|*deleted_client*)
                               echo "the client ID or secret does not belong to this token - use Connect Google Drive again" ;;
        *storageQuotaExceeded*) echo "Google Drive is full" ;;
        *ateLimitExceeded*|*"Quota exceeded"*|*rate_limit*) echo "Google allows no more requests right now (use your own client ID)" ;;
        *accessNotConfigured*|*"has not been used in project"*) echo "the Google Drive API is off in your Google Cloud project" ;;
        *) echo "Google Drive does not answer" ;;
    esac
}

db_drive_connect() {
    db_drive_install || return 1
    local t="Connect Google Drive" id="" secret="" tok cmd='rclone authorize "drive"' err
    if ui_yesno "$t" "Do you have your own Google client ID? (recommended)

Without one, rclone's shared ID is used. All rclone users share its limits,
so Google often refuses it. How to make your own (free):
  https://rclone.org/drive/#making-your-own-client-id
Publish the app there (In production). While it is in Testing, Google
ends the login after 7 days."; then
        while :; do
            id=$(ui_input "$t" "Client ID (ends with .apps.googleusercontent.com):" "$(sed -n 's/^client_id = //p' "$DB_RCLONE_CONF" 2>/dev/null)") || return 1
            id=$(tr -d '[:space:]' <<<"$id"); db_drive_id_ok "$id" && break
            ui_msg "$t" "That is not a client ID. It looks like 1234-abc.apps.googleusercontent.com"
        done
        while :; do
            secret=$(ui_password "$t" "Client secret:") || return 1
            secret=$(tr -d '[:space:]' <<<"$secret"); db_drive_secret_ok "$secret" && break
            ui_msg "$t" "That is not a client secret (it often starts with GOCSPX-)."
        done
        cmd="rclone authorize \"drive\" \"$id\" \"YOUR-CLIENT-SECRET\""
    fi
    ui_msg "$t" "This server has no web browser, so Google is asked from your own computer:

  1. Install rclone on your computer:  https://rclone.org/downloads/
  2. Run:
$cmd
  3. A browser opens - log in to Google and allow access.
  4. rclone prints a line that starts with {\"access_token\": ...
     Copy that whole line (from { to }) and paste it in the next box.
     Do not send it to anyone: it opens your Google Drive."
    tok=$(ui_input "$t" "Paste the token line ({\"access_token\": ... }):") || return 1
    tok=$(tr -d '\r\n' <<<"$tok"); tok=${tok%"${tok##*[![:space:]]}"}
    if ! db_drive_token_ok "$tok"; then
        ui_msg "Google Drive" "That is not the token line. It starts with {\"access_token\" and ends with }."
        return 1
    fi
    # A new token works for an hour with any client ID. Marked as expired, rclone has to renew
    # it during the test, so a login that would end in an hour is refused now.
    tok=$(sed -E 's/,[[:space:]]*"(expiry|expires_in)"[[:space:]]*:[[:space:]]*("[^"]*"|[0-9]+)//g; s/\}$/,"expiry":"2000-01-01T00:00:00Z"}/' <<<"$tok")
    mkdir -p "$CONF_DIR"
    local new="$DB_RCLONE_CONF.new"          # tested first: a bad token never replaces a working one
    ( umask 077; { printf '[gdrive]\ntype = drive\nscope = drive\n'
                   [[ -z $id ]] || printf 'client_id = %s\nclient_secret = %s\n' "$id" "$secret"
                   printf 'token = %s\n' "$tok"; } >"$new" )
    chmod 600 "$new"
    ui_info "Google Drive" "Testing the connection..."
    if err=$(rclone --config "$new" lsd gdrive: 2>&1 >/dev/null); then
        mv -f "$new" "$DB_RCLONE_CONF"
        log "database: Google Drive connected"
        ui_msg "Google Drive" "Connected, and renewing the login works. Backups will be copied to:  $DB_DRIVE_DIR"
        return 0
    fi
    rm -f "$new"
    err=$(db_drive_why <<<"$err")
    log "FAIL database: Google Drive test: $err"
    ui_msg "Google Drive" "Not connected: $err.
If you made the token with your own client ID, enter that same ID and secret here.$(db_drive_ready && echo "
The connection from before is kept.")"
    return 1
}

db_drive_test() {
    local err
    db_drive_ready || { ui_msg "Google Drive" "Not connected yet. Use: Connect Google Drive."; return 1; }
    if err=$(db_rclone lsd gdrive: 2>&1 >/dev/null); then ui_msg "Google Drive" "Google Drive answers. Folder: $DB_DRIVE_DIR"
    else ui_msg "Google Drive" "It does not work: $(db_drive_why <<<"$err")."; return 1; fi
}

db_drive_disconnect() { rm -f "$DB_RCLONE_CONF"; log "database: Google Drive disconnected"; }

# On Drive each database has its own folder, named after its app:
#   $DB_DRIVE_DIR/shop-web/shop-web-2026-12-30-03-00-00.dump      (here: shop_web_2026-12-30_030000.dump)
# Versions before 1.17 put every file straight into $DB_DRIVE_DIR under its name from here.
# Both are read; db_drive_tidy moves the old ones.

# db_drive_folder <db>  - the app's name when an app uses it (shop_web -> shop-web), else its own
db_drive_folder() {
    local a=${1//_/-}
    if grep -qsxF "APP_DB=$1" "${DP_APPS_DIR:-/nonexistent}/$a/app.conf"; then echo "$a"; else echo "$1"; fi
}

# db_drive_path <name here>  - its path below $DB_DRIVE_DIR
db_drive_path() {
    local re="^(.+)_([0-9]{4}-[0-9]{2}-[0-9]{2})_([0-9]{2})([0-9]{2})([0-9]{2})?\.(dump|sql)$" n
    [[ $1 =~ $re ]] || { echo "$1"; return; }
    n=$(db_drive_folder "${BASH_REMATCH[1]}")
    echo "$n/$n-${BASH_REMATCH[2]}-${BASH_REMATCH[3]}-${BASH_REMATCH[4]}-${BASH_REMATCH[5]:-00}.${BASH_REMATCH[6]}"
}

# db_drive_index  - "<db>|<stamp>|<dump or sql>|<bytes>|<path>" per backup on Drive, newest
# first; 1 = Drive could not be read
db_drive_index() {
    local list
    list=$(db_rclone lsf -R --max-depth 2 --files-only --format ps --separator '|' "gdrive:$DB_DRIVE_DIR" 2>/dev/null) || return 1
    sed -nE -e 's#^(([a-z0-9_-]+)/\2-([0-9]{4}-[0-9]{2}-[0-9]{2})-([0-9]{2})-([0-9]{2})-([0-9]{2})\.(dump|sql))\|([0-9]+)$#\2|\3_\4\5\6|\7|\8|\1#p' \
            -e "s#^(([a-z0-9_]+)_(${DB_STAMP_RE})\.(dump|sql))\|([0-9]+)\$#\2|\3|\4|\5|\1#p" <<<"$list" |
        awk -F'|' -v OFS='|' '{gsub(/-/, "_", $1); print}' | sort -t'|' -k2,2r -k1,1
}

# db_drive_upload <file...>  - copies, then checks each file is there with the same size
db_drive_upload() {
    local f name to want got err
    DB_DRIVE_ERROR=""
    for f in "$@"; do
        name=${f##*/} to="gdrive:$DB_DRIVE_DIR/$(db_drive_path "${f##*/}")"
        if ! err=$(db_rclone copyto "$f" "$to" 2>&1 >/dev/null); then
            DB_DRIVE_ERROR="could not copy $name: $(db_drive_why <<<"$err")"; log "FAIL database: drive copy: $DB_DRIVE_ERROR"; return 1
        fi
        want=$(stat -c %s "$f")
        got=$(db_rclone lsf --format sp "$to" 2>/dev/null | head -n1 | cut -d';' -f1)
        if [[ $got != "$want" ]]; then
            DB_DRIVE_ERROR="$name is not complete on Drive"; log "FAIL database: drive check $name"; return 1
        fi
    done
    log "database: copied $# file(s) to Google Drive"
    return 0
}

# db_drive_trim  - keeps the newest DB_KEEP_DRIVE copies of each database (and roles)
db_drive_trim() {
    local list p
    list=$(db_drive_index) || return 1
    awk -F'|' -v keep="$DB_KEEP_DRIVE" 'NF && ++n[$1 "|" $3] > keep {print $5}' <<<"$list" |
        while IFS= read -r p; do db_rclone deletefile --drive-use-trash=false "gdrive:$DB_DRIVE_DIR/$p" </dev/null >/dev/null 2>&1; done
}

# db_drive_tidy  - moves files with an old name into their folder (Drive renames them, nothing
# is copied). At most 100 per run and stops at the first problem: the next backup goes on, and
# a file that was not moved is still listed, counted and restored.
db_drive_tidy() {
    local list db stamp ext size p n=0
    list=$(db_drive_index) || return 1
    while IFS='|' read -r db stamp ext size p; do
        [[ -n $p && $p != */* ]] || continue
        (( n < 100 )) || break
        db_rclone moveto --ignore-existing "gdrive:$DB_DRIVE_DIR/$p" "gdrive:$DB_DRIVE_DIR/$(db_drive_path "$p")" </dev/null >/dev/null 2>&1 ||
            { log "FAIL database: drive move $p"; break; }
        n=$(( n + 1 ))
    done <<<"$list"
    (( n == 0 )) || log "database: moved $n older backup(s) on Google Drive into their folders"
    return 0
}

# for Restore: names as they are on this server, newest first
db_drive_list() { db_drive_index | awk -F'|' '$3 == "dump" {print $1 "_" $2 ".dump"}'; }
db_drive_get() {
    local p
    p=$(db_drive_index | awk -F'|' -v n="$1" '!p && $1 "_" $2 "." $3 == n {p = $5} END {print p}')
    [[ -n $p ]] && db_rclone copyto "gdrive:$DB_DRIVE_DIR/$p" "$2" >/dev/null 2>&1 && [[ -s $2 ]]
}
