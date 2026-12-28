# shellcheck shell=bash
# =============================================================================
#  12-alerts/restoretest.sh - weekly proof that the backups can be restored
#  (Alerts > Restore test; RESTORE_TEST "Sun 05:00" or off)
#
#  The Alerts pass only starts it (rt_due -> rt_start): it runs as its own
#  process  server-manager.sh --restore-test  (lock + 2 h timeout), which runs
#  --restore-test-work:
#    databases      the newest local dump of each one is restored into
#                   smtest_<db>, its tables are counted, and it is dropped again
#    server backup  the newest local file is opened with the key and its parts
#                   are checked (nothing is restored)
#  Only databases named smtest_* that this test made itself are ever dropped.
# =============================================================================

RT_TIMEOUT=7200                 # the whole test, seconds
RT_MAX_BYTES=5368709120         # dumps over 5 GB are not tested weekly
RT_SPARE=524288000              # free disk needed: 2 x the dump + 500 MB

_rt_last_file() { echo "$STATE_DIR/restore-test-last"; }
_rt_made_file() { echo "$STATE_DIR/restore-test-made"; }   # smtest_* made and not dropped yet
_rt_marker()    { echo "$AL_STATE/restore_test_at"; }      # epoch of the last start

# rt_last  - "<date> <time> OK|FAILED|SKIPPED <details>", or nothing
rt_last() { cat "$(_rt_last_file)" 2>/dev/null; }

_rt_dow() { # Mon..Sun -> 1..7 (date +%u)
    case $1 in Mon) echo 1 ;; Tue) echo 2 ;; Wed) echo 3 ;; Thu) echo 4 ;; Fri) echo 5 ;; Sat) echo 6 ;; *) echo 7 ;; esac
}

# rt_due  - 0 when the weekly test should start now. The first call only remembers
# "now", so switching it on never starts a test at once.
rt_due() {
    [[ -n ${RESTORE_TEST:-} && $RESTORE_TEST != off ]] || return 1
    local m now last day hm back due
    m=$(_rt_marker); now=$(date +%s)
    if [[ ! -s $m ]]; then mkdir -p "${m%/*}"; echo "$now" >"$m"; return 1; fi
    read -r last <"$m"; [[ $last =~ ^[0-9]+$ ]] || last=0
    day=${RESTORE_TEST% *} hm=${RESTORE_TEST#* }
    back=$(( ($(date +%u) - $(_rt_dow "$day") + 7) % 7 ))
    due=$(date -d "$(date -d "-$back days" +%F) $hm" +%s) || return 1
    (( due > now )) && due=$(( due - 7 * 86400 ))
    (( last < due ))
}

# rt_start  - remember the start and run the test beside the Alerts pass
rt_start() {
    local m; m=$(_rt_marker); mkdir -p "${m%/*}"; date +%s >"$m"
    _rt_spawn
}
# Under systemd the test is its own unit: the Alerts unit is oneshot, and systemd kills what
# is left in it when the pass ends. fd 9 (the Alerts lock) is never handed to the test.
_rt_spawn() {
    if has_systemd; then
        systemd-run --unit=server-manager-restore-test --collect --quiet \
            /bin/bash "$BASE_DIR/server-manager.sh" --restore-test 9>&- >/dev/null 2>&1
    else
        ( setsid nohup /bin/bash "$BASE_DIR/server-manager.sh" --restore-test 9>&- >/dev/null 2>&1 & )
    fi
}
_rt_work_cmd() { timeout "$RT_TIMEOUT" /bin/bash "$BASE_DIR/server-manager.sh" --restore-test-work; }

_rt_write() { mkdir -p "$STATE_DIR"; echo "$(date '+%F %H:%M') $1 $2" >"$(_rt_last_file)"; }
_rt_tell() { tg_load 2>/dev/null || return 0; alert_event "❌" "Restore test FAILED: $1. The backups may not be usable."; }

# rt_cli  - --restore-test (and Alerts > Restore test > Run now): one at a time, 2 h at most
rt_cli() {
    mkdir -p "$STATE_DIR"
    (
        flock -n 7 || { echo "a restore test is already running"; exit 0; }
        _rt_work_cmd; rc=$?
        if (( rc == 124 )); then
            _rt_write FAILED "took longer than 2 hours"; _rt_tell "took longer than 2 hours"
            _rt_after_kill
        fi
        rt_last
        exit "$rc"
    ) 7>>"$STATE_DIR/restore-test.lock"
}

_rt_test_name() { echo "smtest_${1:0:56}"; }
_rt_is_ours() { grep -qx -- "$1" "$(_rt_made_file)" 2>/dev/null; }
_rt_forget() { local f; f=$(_rt_made_file); [[ -f $f ]] && sed -i "/^$1\$/d" "$f"; return 0; }

# _rt_drop <name>  - drops a test copy this test made; refuses anything else
_rt_drop() {
    [[ $1 == smtest_* ]] && db_valid_name "$1" && _rt_is_ours "$1" || return 1
    db_drop_db "$1" || return 1
    _rt_forget "$1"
}

# _rt_free_bytes <dir>  - free bytes on the disk of <dir>
_rt_free_bytes() { df -PB1 "$1" 2>/dev/null | awk 'NR == 2 {print $4}'; }
_rt_sb_free_bytes() { _rt_free_bytes "$SB_DIR"; }

# _rt_after_kill  - a run stopped by the timeout: its test copies and the opened server
# backup (decrypted files) are removed at once
_rt_after_kill() {
    local n
    rm -rf -- "${SB_DIR:?}"/.rt.* 2>/dev/null
    [[ -s $(_rt_made_file) ]] || return 0
    declare -F db_installed >/dev/null && db_installed && [[ $(db_state) == healthy ]] || return 0
    (
        flock -w 600 9 || exit 0
        for n in $(cat "$(_rt_made_file)"); do _rt_drop "$n"; done
    ) 9>>"$STATE_DIR/db-backup.lock"
}

# _rt_db <db>  - prints why on failure / skip; 0 ok, 1 failed, 2 skipped
_rt_db() {
    local d=$1 f size free live need
    f=$(db_local_backups | grep -E "^${d}_${DB_STAMP_RE}\.dump$" | head -n1)
    [[ -n $f ]] || { echo "no local backup"; return 2; }
    f="$DB_BACKUP_DIR/$f"; size=$(stat -c %s "$f")
    (( size > RT_MAX_BYTES )) && { echo "too big to test weekly"; return 2; }
    # the copy lands where PostgreSQL keeps its data; a database is often several times its
    # compressed dump, so the live size counts when it is bigger than 2 x the dump
    live=$(db_sql 2>/dev/null <<<"SELECT pg_database_size('$d');"); [[ $live =~ ^[0-9]+$ ]] || live=0
    need=$(( 2 * size > live ? 2 * size : live )); need=$(( need + RT_SPARE ))
    free=$(_rt_free_bytes "$DB_DATA")
    [[ $free =~ ^[0-9]+$ ]] && (( free < need )) && { echo "not enough free disk"; return 2; }
    (
        flock -w 600 9 || { echo "the Database was busy"; exit 2; }
        _rt_db_locked "$d" "$f"
    ) 9>>"$STATE_DIR/db-backup.lock"
}

_rt_db_locked() {
    local d=$1 f=$2 n why="" want got rows
    n=$(_rt_test_name "$d")
    if db_db_exists "$n"; then
        if _rt_is_ours "$n"; then _rt_drop "$n" || { echo "could not drop the old test copy $n"; return 1; }
        else echo "a database named $n already exists"; return 2; fi
    fi
    echo "$n" >>"$(_rt_made_file)"
    if ! db_sql >/dev/null 2>&1 <<<"CREATE DATABASE $n;"; then _rt_forget "$n"; echo "could not create $n"; return 1; fi
    if ! docker exec -i "$DB_CT" pg_restore -U postgres --no-owner --no-privileges -d "$n" <"$f" >/dev/null 2>&1; then
        why="pg_restore failed"
    else
        want=$(docker exec -i "$DB_CT" pg_restore --list <"$f" 2>/dev/null | awk '!/^;/ && $4 == "TABLE" && $5 != "DATA"' | wc -l)
        got=$(db_sql "$n" 2>/dev/null <<<"SELECT count(*) FROM pg_tables WHERE schemaname NOT IN ('pg_catalog','information_schema');")
        if [[ $got != "$want" ]]; then why="${got:-0} of $want tables"
        elif (( want > 0 )); then
            rows=$(db_sql "$n" 2>/dev/null <<<"ANALYZE; SELECT count(*) FROM pg_class c JOIN pg_namespace s ON s.oid = c.relnamespace WHERE c.relkind IN ('r','p') AND s.nspname NOT IN ('pg_catalog','information_schema') AND c.reltuples > 0;")
            [[ $rows =~ ^[0-9]+$ ]] && (( rows > 0 )) || why="every table is empty"
        fi
    fi
    _rt_drop "$n"
    [[ -z $why ]] && return 0
    echo "$why"; return 1
}

# _rt_server  - open the newest local server backup and check its parts
_rt_server() {
    local f dir p rc=0 size free
    f=$(sb_local_list | head -n1)
    # opened next to the backups (not /tmp, which may be RAM); needs room for the dumps in it
    size=$(stat -c %s "$SB_DIR/$f" 2>/dev/null || echo 0); free=$(_rt_sb_free_bytes)
    [[ $free =~ ^[0-9]+$ ]] && (( free < 3 * size )) && { echo "not enough free disk"; return 2; }
    mkdir -p "$SB_DIR"; dir=$(mktemp -d "$SB_DIR/.rt.XXXXXX") || { echo "could not make a work folder in $SB_DIR"; return 1; }
    chmod 700 "$dir"
    if ! sb_open "$SB_DIR/$f" "$(cat "$SB_KEY")" "$dir"; then
        echo "${SB_REASON:-could not open it}"; rc=1
    else
        for p in $(sb_manifest "$dir" PARTS); do
            [[ -e $dir/$p ]] || { echo "part $p missing"; rc=1; break; }
        done
    fi
    rm -rf -- "${dir:?}"
    return "$rc"
}

# rt_work  - --restore-test-work: test, write the result, say a failure on Telegram
rt_work() {
    local ok=() bad=() skip=() d why rc ndb=0 details=""
    if declare -F db_installed >/dev/null && db_installed && db_have_docker && [[ $(db_state) == healthy ]]; then
        for d in $(db_list_dbs 2>/dev/null); do
            [[ $d == smtest_* ]] && continue
            why=$(_rt_db "$d"); rc=$?
            case $rc in
                0) ok+=("$d"); ndb=$(( ndb + 1 )); echo "ok      database $d" ;;
                1) bad+=("$d - $why"); echo "FAILED  database $d - $why" ;;
                *) skip+=("$d - $why"); echo "skipped database $d - $why" ;;
            esac
        done
    fi
    if declare -F sb_key_have >/dev/null && sb_key_have && [[ -n $(sb_local_list 2>/dev/null) ]]; then
        why=$(_rt_server); rc=$?
        case $rc in
            0) ok+=("server backup"); echo "ok      server backup" ;;
            1) bad+=("server backup - $why"); echo "FAILED  server backup - $why" ;;
            *) skip+=("server backup - $why"); echo "skipped server backup - $why" ;;
        esac
    fi
    if (( ${#ok[@]} + ${#bad[@]} + ${#skip[@]} == 0 )); then echo "nothing to test"; return 0; fi

    if (( ${#bad[@]} )); then
        details=$(IFS=';'; echo "${bad[*]}" | sed 's/;/; /g')
        _rt_write FAILED "$details"
        _rt_tell "${bad[0]}"
        return 1
    fi
    local skipped=""
    (( ${#skip[@]} )) && skipped="skipped: $(IFS=';'; echo "${skip[*]}" | sed 's/;/; /g')"
    if (( ${#ok[@]} )); then
        (( ndb )) && details="$ndb database$( (( ndb > 1 )) && echo s)"
        [[ " ${ok[*]} " == *" server backup "* ]] && details+="${details:+, }server backup"
        _rt_write OK "$details${skipped:+; $skipped}"
    else
        _rt_write SKIPPED "$skipped"
    fi
    return 0
}
