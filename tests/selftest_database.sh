#!/usr/bin/env bash
# Self-test of the Database menu on a real server, against the PostgreSQL and
# Google Drive that server-manager already set up. Run as root:
#   sudo bash /opt/server-manager/tests/selftest_database.sh [--keep]
# It makes a throw-away user + database, writes rows the way an app does,
# backs up, deletes the database, restores it, then (when Google Drive is
# connected) checks the copy on Drive and restores from it too.
# Everything it made is removed at the end, unless --keep is given.
# Telegram messages are sent like for real use (if Telegram is set up).
# shellcheck disable=SC1090,SC1091
set -u
set -o pipefail

SELF="$(readlink -f "${BASH_SOURCE[0]}")"
BASE_DIR="$(dirname "$(dirname "$SELF")")"
LIB_DIR="$BASE_DIR/lib"
KEEP=""; [[ ${1:-} == --keep ]] && KEEP=1

[[ $(uname -s) == Linux ]] || { echo "Run this on the Linux server." >&2; exit 1; }
(( BASH_VERSINFO[0] >= 4 )) || { echo "bash 4 or newer is required." >&2; exit 1; }
if (( EUID != 0 )); then
    command -v sudo >/dev/null 2>&1 && exec sudo -- bash "$SELF" "$@"
    echo "Please run as root." >&2; exit 1
fi

# --- load server-manager the same way server-manager.sh does ----------------------
source "$LIB_DIR/core.sh"
source "$LIB_DIR/ui.sh"
SERVER_MANAGER_UI=plain
core_init || exit 1
shopt -s nullglob
for f in "$LIB_DIR"/shared/*.sh "$LIB_DIR"/modules/*/module.sh; do source "$f"; done
shopt -u nullglob

# no screens: print messages and carry on
ui_msg()  { printf '       [%s] %s\n' "$1" "$2" | sed '2,$s/^/       /'; }
ui_text() { sed 's/^/       /'; }
ui_info() { :; }
ui_yesno() { return 0; }
clear()   { :; }
DB_QUIET=1
db_load

# --- report ------------------------------------------------------------------------
fails=0 passed=0 skipped=0
step() { echo; echo "== $*"; }
check() { # name cmd...
    if "${@:2}"; then echo "  PASS $1"; passed=$(( passed + 1 ))
    else echo "  FAIL $1"; fails=$(( fails + 1 )); return 1; fi
}
not_() { ! "$@"; }
skip() { echo "  SKIP $1"; skipped=$(( skipped + 1 )); }

# --- names for this run --------------------------------------------------------------
tag=$(tr -dc 'a-z0-9' </dev/urandom | head -c 6)
U="sm_selftest_$tag"            # database user
D="sm_selftest_$tag"            # database (owned by the user)
D2="sm_selftest_${tag}_drive"   # restored from Google Drive
ROWS=1000
MARK="selftest-$tag-$(date +%s)"
P="" DUMP="" STAMP="" ENVF=""
LAST="$STATE_DIR/db-last-backup" LAST_SAVE=""
[[ -f $LAST ]] && LAST_SAVE=$(cat "$LAST")   # this test must not change "last backup" in the menu

cleanup() {
    rm -f "$TMP_FILE" "$ENVF"
    if [[ -n $KEEP ]]; then
        echo; echo "--keep: left in place: user $U, databases $D $D2, files ${DUMP:+$DUMP }(and on Drive)"
        echo "  password: $P"
        return
    fi
    echo; echo "== Cleaning up"
    local d f
    for d in "$D2" "$D" "${D2:0:50}_restoring" "${D:0:50}_restoring"; do
        db_db_exists "$d" 2>/dev/null && db_drop_db "$d" && echo "  dropped database $d"
    done
    db_user_exists "$U" 2>/dev/null && db_drop_user "$U" && echo "  deleted user $U"
    for f in "$DB_BACKUP_DIR/${D}"_*.dump "$DB_BACKUP_DIR/${D2}"_*.dump "$DB_BACKUP_DIR/${D}"_*.dump.selftest-hold ${STAMP:+"$DB_BACKUP_DIR/_roles_$STAMP.sql"}; do
        [[ -e $f ]] && rm -f -- "$f" && echo "  removed $f"
    done
    if [[ -n $STAMP ]] && db_drive_ready; then
        for f in "${D}_$STAMP.dump" "_roles_$STAMP.sql"; do
            db_rclone deletefile --drive-use-trash=false "gdrive:$DB_DRIVE_DIR/$(db_drive_path "$f")" >/dev/null 2>&1 &&
                echo "  removed $f from Google Drive"
        done
        db_rclone rmdir "gdrive:$DB_DRIVE_DIR/$D" >/dev/null 2>&1       # only when empty
    fi
    if [[ -n $LAST_SAVE ]]; then printf '%s\n' "$LAST_SAVE" >"$LAST"; else rm -f "$LAST"; fi
}
trap cleanup EXIT

# psql as the app would: over the Docker network, with the user's own password.
# The password goes in a 600 env file, not on the command line.
app_sql() { # sql  (database $APP_DB)
    docker run --rm -i --network "$DB_NET" --env-file "$ENVF" "$DB_IMAGE" \
        psql -v ON_ERROR_STOP=1 -h "$DB_CT" -U "$U" -d "${APP_DB:-$D}" -qAt <<<"$1"
}
count_rows() { APP_DB=$1 app_sql "SELECT count(*) FROM selftest_items;" 2>/dev/null; }
has_mark()   { [[ $(APP_DB=$1 app_sql "SELECT note FROM selftest_items WHERE id = 0;" 2>/dev/null) == "$MARK" ]]; }

echo "Database self-test - server-manager $VERSION"
echo "  test user/database: $U   rows: $ROWS"

step "1. PostgreSQL is running"
check "PostgreSQL installed and healthy ($DB_IMAGE)" db_need_running || exit 1
if db_drive_ready; then DRIVE=1; echo "  Google Drive is connected (folder $DB_DRIVE_DIR)"
else DRIVE=""; echo "  Google Drive is NOT connected - Drive steps will be skipped"; fi

step "2. Create a DB user with a password"
P=$(db_create_user "$U" "$D")
check "user $U created with its own database $D" test -n "$P" || exit 1
check "password is 24 letters/digits" eval '[[ $P =~ ^[A-Za-z0-9]{24}$ ]]'
check "saved in the credentials file" eval '[[ $(db_creds_get "$U") == "$D $P" ]]'
ENVF=$(mktemp); chmod 600 "$ENVF"; printf 'PGPASSWORD=%s\n' "$P" >"$ENVF"

step "3. Write data (as an app over the Docker network)"
check "write $ROWS rows + marker" app_sql "
CREATE TABLE selftest_items (id int PRIMARY KEY, note text, made timestamptz DEFAULT now());
INSERT INTO selftest_items (id, note) SELECT g, md5(g::text) FROM generate_series(1, $ROWS) g;
INSERT INTO selftest_items (id, note) VALUES (0, '$MARK');" || exit 1
check "read it back: $(( ROWS + 1 )) rows" test "$(count_rows "$D")" = $(( ROWS + 1 ))
check "wrong password is refused" not_ docker run --rm --network "$DB_NET" -e PGPASSWORD=wrong "$DB_IMAGE" \
    psql -h "$DB_CT" -U "$U" -d "$D" -qAtc "SELECT 1" -o /dev/null 2>/dev/null

step "4. Back up${DRIVE:+ (and copy to Google Drive)}"
out=$(db_backup_run "$D" 2>&1); rc=$?
echo "  $out"
DUMP=$(ls -1 "$DB_BACKUP_DIR/${D}"_*.dump 2>/dev/null | sort | tail -n1)
STAMP=$(sed -nE "s/^.*_(${DB_STAMP_RE})\.dump$/\1/p" <<<"$DUMP")
check "backup command OK" test $rc -eq 0
check "dump file made: ${DUMP##*/}" test -s "$DUMP" || exit 1
check "dump file is private (600)" test "$(stat -c %a "$DUMP")" = 600
check "dump file reads fully" eval 'docker exec -i "$DB_CT" pg_restore --list <"$DUMP" >/dev/null 2>&1'

step "5. Delete the database"
check "database $D deleted" db_drop_db "$D"
check "it is gone" not_ db_db_exists "$D"
check "the app can no longer read it" not_ count_rows "$D"

step "6. Restore from the local backup file"
check "restore ${DUMP##*/} into $D" db_restore "$DUMP" "$D"
check "all $(( ROWS + 1 )) rows are back" test "$(count_rows "$D")" = $(( ROWS + 1 ))
check "marker row is back" has_mark "$D"
check "user $U still owns it" test "$(db_sql <<<"SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = '$D';")" = "$U"

step "7. Google Drive"
if [[ -z $DRIVE ]]; then
    skip "Google Drive is not connected (Database > Google Drive > Connect)"
else
    name=${DUMP##*/}
    want=$(stat -c %s "$DUMP")
    got=$(db_rclone lsf --format sp "gdrive:$DB_DRIVE_DIR/$(db_drive_path "$name")" 2>/dev/null | head -n1 | cut -d';' -f1)
    check "$name is on Drive, same size ($want bytes)" test "$got" = "$want"
    check "listed for Restore from Drive" eval 'db_drive_list | grep -qx "$name"'
    mv -- "$DUMP" "$DUMP.selftest-hold"          # make sure the restore really downloads
    check "download + restore from Drive into $D2" db_restore_from_drive "$name" "$D2"
    check "downloaded file is the same size" test "$(stat -c %s "$DUMP" 2>/dev/null)" = "$want"
    check "all $(( ROWS + 1 )) rows in $D2" test "$(count_rows "$D2")" = $(( ROWS + 1 ))
    check "marker row in $D2" has_mark "$D2"
    rm -f -- "$DUMP.selftest-hold"
fi

echo
echo "---- $passed passed, $fails failed, $skipped skipped"
(( fails == 0 ))
