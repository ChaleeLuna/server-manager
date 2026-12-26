#!/usr/bin/env bash
# Tests for lib/modules/48-backup - run with tests/run.sh (Docker)
# System paths live under $SB_ROOT (a temp folder); every command that changes the
# system is a stub that writes to $T/cmd.log.
# shellcheck disable=SC2030,SC2031,SC1090,SC1091,SC2016
source /src/tests/assert.sh

setup_env() {
    T=$(mktemp -d)
    source /src/lib/core.sh
    CONF_DIR=$T/etc/server-manager STATE_DIR=$T/state LOG_FILE=$T/sm.log
    mkdir -p "$CONF_DIR" "$STATE_DIR"
    register_module() { :; }
    source_module_files() { :; }
    local f
    for f in /src/lib/shared/*.sh /src/lib/modules/12-alerts/*.sh /src/lib/modules/20-users/*.sh \
             /src/lib/modules/45-database/*.sh /src/lib/modules/47-deploy/config.sh \
             /src/lib/modules/47-deploy/cloudflare.sh /src/lib/modules/70-ram/swap.sh \
             /src/lib/modules/85-system/system.sh /src/lib/modules/48-backup/*.sh; do
        [[ $(basename "$f") == module.sh ]] || source "$f"
    done
    CACHE_DIR=$STATE_DIR/cache OPT_DIR=$STATE_DIR/optimize
    DB_DIR=$CONF_DIR/postgres DB_COMPOSE=$CONF_DIR/postgres/compose.yml DB_ENV=$CONF_DIR/postgres/postgres.env
    DB_CONF=$CONF_DIR/postgres/settings.conf DB_CREDS=$CONF_DIR/postgres/credentials
    DB_DATA=$T/data DB_BACKUP_DIR=$T/backups DB_RCLONE_CONF=$CONF_DIR/rclone.conf
    DP_APPS_DIR=$CONF_DIR/apps DP_CFD_DIR=$CONF_DIR/cloudflared DP_CF_CONF=$CONF_DIR/cloudflare.conf
    SB_ROOT=$T/root SB_DIR=$T/sbackups SB_CONF=$CONF_DIR/backup.conf SB_KEY=$CONF_DIR/backup.key
    SB_UNIT_DIR=$T/units SB_CRON=$T/cron SB_PROC_SWAPS=$T/swaps SB_SAVE_DIR=$T/saved
    mkdir -p "$SB_ROOT/etc" "$SB_UNIT_DIR"; : >"$SB_PROC_SWAPS"
    printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$SB_ROOT/etc/os-release"
    : >"$T/passwd"; : >"$T/group"; : >"$T/idgroups"
    touch "$T/cmd.log" "$T/docker.log" "$T/rclone.log" "$T/tg.log" "$T/ui.log"

    # stubs ------------------------------------------------------------------------
    _log() { echo "$*" >>"$T/cmd.log"; }
    getent() {
        local db=$1 key=${2:-}
        if [[ -n $key ]]; then grep "^$key:" "$T/$db" || return 2; else cat "$T/$db"; fi
    }
    id() {
        case $1 in
            -nG) sed -n "s/^$2 //p" "$T/idgroups" ;;
            -gn) echo "$2" ;;
            *)   command id "$@" ;;
        esac
    }
    timedatectl() { _log "timedatectl $*"; [[ $1 == show ]] && echo Asia/Bangkok; return 0; }
    for c in ufw systemctl sshd visudo useradd groupadd usermod gpasswd hostnamectl sysctl apt-get chown; do
        eval "$c() { _log \"$c \$*\"; _${c//-/_}_reply \"\$@\"; }"
        eval "_${c//-/_}_reply() { return 0; }"
    done
    chpasswd() { _log "chpasswd $*"; cat >>"$T/chpasswd.in"; }
    has_systemd() { return 0; }
    alerts_enabled() { [[ -f $T/alerts-on ]]; }
    docker() {
        echo "docker $*" >>"$T/docker.log"
        [[ " $* " == *" -i "* ]] && cat >>"$T/docker.stdin"
        _docker_reply "$@"
    }
    _docker_reply() { return 0; }
    rclone() { echo "rclone $*" >>"$T/rclone.log"; _rclone_reply "$@"; }
    _rclone_reply() { return 0; }
    alert_event() { echo "$1 $2" >>"$T/tg.log"; }
    tg_load() { return 0; }
    _answer() {
        [[ -f $T/answers ]] || printf '%s\n' "${ANSWERS:-}" >"$T/answers"
        local a; a=$(head -n1 "$T/answers"); sed -i 1d "$T/answers"; printf '%s' "$a"
    }
    ui_msg()   { printf 'MSG %s\n%s\n' "$1" "$2" >>"$T/ui.log"; }
    ui_text()  { echo "TEXT $1" >>"$T/ui.log"; cat >>"$T/ui.log"; }
    ui_info()  { :; }
    ui_yesno() { printf 'YESNO %s\n%s\n' "$1" "$2" >>"$T/ui.log"; [[ $(_answer) == yes ]]; }
    ui_input() { printf 'INPUT %s\n%s\n' "$1" "$2" >>"$T/ui.log"; local a; a=$(_answer); [[ -n $a ]] || return 1; printf '%s' "$a"; }
    ui_password() { ui_input "$@"; }
    ui_menu()  { printf 'MENU %s\n' "$1" >>"$T/ui.log"; local a; a=$(_answer); [[ -n $a ]] || return 1; printf '%s' "$a"; }
    ui_checklist() { printf 'CHECK %s\n' "$1" >>"$T/ui.log"; local a; a=$(_answer); [[ $a == cancel ]] && return 1; tr ' ' '\n' <<<"$a"; }
    clear() { :; }
}

# helpers ---------------------------------------------------------------------------
_user() { # name uid gecos groups [hash]
    echo "$1:x:$2:$2:$3:/home/$1:/bin/bash" >>"$T/passwd"
    echo "$1:x:$2:" >>"$T/group"
    echo "$1 $1 $4" >>"$T/idgroups"
    mkdir -p "$SB_ROOT/etc"; echo "$1:${5:-\$6\$hash}:19000:0:99999:7:::" >>"$SB_ROOT/etc/shadow"
}
_key() { mkdir -p "$SB_ROOT/home/$1/.ssh"; printf '%s\n' "$2" >>"$SB_ROOT/home/$1/.ssh/authorized_keys"; }
_put() { mkdir -p "$(dirname "$SB_ROOT$1")"; printf '%s\n' "${2:-x}" >"$SB_ROOT$1"; }
_has() { compgen -G "$1" >/dev/null; }

# --- Task 1: settings, key, collect ------------------------------------------------
test_key_new_format() {
    local k; k=$(sb_key_new)
    assert_true "32 chars from the alphabet" grep -Eqx '[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{32}' "$SB_KEY"
    assert_eq "$k" "$(cat "$SB_KEY")" "printed = stored"
    assert_eq 600 "$(stat -c %a "$SB_KEY")" "mode"
    assert_true "have" sb_key_have
    assert_true "shown in groups" grep -Eqx '([A-Z2-9]{4}-){7}[A-Z2-9]{4}' <(sb_key_show)
}
test_key_norm() {
    assert_eq K7QMABCD "$(sb_key_norm " k7qm-ab cd ")" "normalized"
}
test_settings_defaults_and_bad_values() {
    sb_load
    assert_eq "off 3 14" "$SB_SCHEDULE $SB_KEEP_LOCAL $SB_KEEP_DRIVE" "defaults"
    printf 'SB_KEEP_LOCAL=0\nSB_SCHEDULE=25:00\nEVIL=1\nSB_KEEP_DRIVE=100\n' >"$SB_CONF"
    sb_load
    assert_eq "off 3 14" "$SB_SCHEDULE $SB_KEEP_LOCAL $SB_KEEP_DRIVE" "bad values ignored"
    SB_KEEP_LOCAL=5 SB_SCHEDULE=03:30; sb_save; SB_KEEP_LOCAL=9; sb_load
    assert_eq "03:30 5" "$SB_SCHEDULE $SB_KEEP_LOCAL" "saved"
    assert_eq 600 "$(stat -c %a "$SB_CONF")" "mode"
}
test_collect_tool_without_key() {
    echo a >"$CONF_DIR/alerts.conf"; sb_key_new >/dev/null
    local w=$T/w; mkdir "$w"; sb_collect "$w"
    assert_true "alerts kept" test -f "$w/tool/alerts.conf"
    assert_false "no key" test -e "$w/tool/backup.key"
}
test_collect_users() {
    _user alice 1000 Alice "sudo docker" '$6$hash'; _user bob 1001 Bob ""
    echo "gh-runner:x:999:999::/var/lib/gh-runner:/usr/sbin/nologin" >>"$T/passwd"
    echo "nobody:x:65534:65534::/nonexistent:/usr/sbin/nologin" >>"$T/passwd"
    _key alice "ssh-ed25519 AAA alice@pc"
    _put /etc/sudoers.d/server-manager-alice "alice ALL=(ALL) ALL"; _put /etc/sudoers.d/server-manager-deploy "gh"
    echo "devs:x:1500:alice,bob" >>"$T/group"
    local w=$T/w; mkdir "$w"; sb_collect "$w"
    assert_contains "$(cat "$w/users/users.txt")" 'alice|/bin/bash|Alice|$6$hash|sudo,docker' "alice line"
    assert_false "no gh-runner" grep -q '^gh-runner|' "$w/users/users.txt"
    assert_false "no nobody" grep -q '^nobody|' "$w/users/users.txt"
    assert_true "alice key" test -f "$w/users/keys/alice"
    assert_false "no bob key" test -e "$w/users/keys/bob"
    assert_true "sudo file" test -f "$w/users/sudo/server-manager-alice"
    assert_false "no deploy sudo" test -e "$w/users/sudo/server-manager-deploy"
    assert_eq "devs|alice,bob" "$(cat "$w/users/groups.txt")" "custom group only"
}
test_collect_system_files() {
    _put /etc/sysctl.d/90-server-manager-bbr.conf; _put /etc/ssh/sshd_config.d/00-server-manager-port.conf "Port 2222"
    _put /etc/ssh/sshd_config.d/50-cloud-init.conf
    local w=$T/w; mkdir "$w"; sb_collect "$w"
    assert_true "sysctl" test -f "$w/system/files/etc/sysctl.d/90-server-manager-bbr.conf"
    assert_true "ssh port" test -f "$w/system/files/etc/ssh/sshd_config.d/00-server-manager-port.conf"
    assert_false "not cloud-init's" test -e "$w/system/files/etc/ssh/sshd_config.d/50-cloud-init.conf"
    assert_contains "$(cat "$w/system/settings.txt")" "TZ=Asia/Bangkok" "time zone"
}
test_collect_swap_size() {
    printf 'Filename Type Size Used Priority\n%s file 2097148 0 -2\n' "$SB_ROOT/swapfile" >"$SB_PROC_SWAPS"
    local w=$T/w; mkdir "$w"; sb_collect "$w"
    assert_contains "$(cat "$w/system/settings.txt")" "SWAP_MB=2048" "swap size"
}
test_collect_manifest_parts() {
    _user alice 1000 Alice ""
    ufw() { return 127; }; _ufw_have() { return 1; }
    local w=$T/w; mkdir "$w"; sb_collect "$w"
    assert_eq "tool users system" "$(sb_manifest "$w" PARTS)" "parts"
    assert_eq "$(hostname)" "$(sb_manifest "$w" HOST)" "host"
    assert_eq "$VERSION" "$(sb_manifest "$w" TOOL_VERSION)" "version"
    assert_eq off "$(sb_manifest "$w" ALERTS)" "alerts"
}
test_collect_firewall_files() {
    _put /etc/ufw/user.rules "r4"; _put /etc/ufw/user6.rules "r6"; _put /etc/ufw/ufw.conf "ENABLED=yes"; _put /etc/default/ufw "IPV6=yes"
    _ufw_have() { return 0; }
    local w=$T/w; mkdir "$w"; sb_collect "$w"
    assert_eq "r4 r6 ENABLED=yes IPV6=yes" "$(cat "$w"/firewall/{user.rules,user6.rules,ufw.conf,default-ufw} | paste -sd' ' -)" "files"
}
test_collect_db_note_when_stopped() {
    mkdir -p "$DB_DIR"; : >"$DB_COMPOSE"
    db_state() { echo exited; }
    local w=$T/w; mkdir "$w"; sb_collect "$w"
    assert_false "no db" test -e "$w/db"
    assert_eq "PostgreSQL not running" "$SB_DB_NOTE" "note"
}
test_collect_db_dumps() {
    mkdir -p "$DB_DIR"; : >"$DB_COMPOSE"
    db_state() { echo healthy; }; db_list_dbs() { echo shop; }
    db_backup_one() { local f="$DB_BACKUP_DIR/${1}_x.dump"; mkdir -p "$DB_BACKUP_DIR"; echo dump >"$f"; echo "$f"; }
    _docker_reply() { [[ $* == *pg_dumpall* ]] && echo "CREATE ROLE shop;"; return 0; }
    local w=$T/w; mkdir "$w"; sb_collect "$w"
    assert_eq dump "$(cat "$w/db/shop.dump" 2>/dev/null)" "dump"
    assert_contains "$(cat "$w/db/_roles.sql" 2>/dev/null)" "CREATE ROLE" "roles"
    assert_eq "" "$SB_DB_NOTE" "no note"
    assert_false "nothing left in the Database backup folder" test -e "$T/backups/shop_x.dump"
}

# --- Task 2: backup run, keep, Drive, schedule ----------------------------------------
_sb_ready() { echo a >"$CONF_DIR/alerts.conf"; sb_key_new >/dev/null; sb_load; }
_drive_on() {
    printf '[gdrive]\ntype = drive\n' >"$DB_RCLONE_CONF"
    _rclone_reply() {
        local last=${!#} n
        case "$*" in
            *"lsf --format sp"*) n=${last##*/}; echo "$(stat -c %s "$SB_DIR/$n");$n" ;;
            *"lsf --format p"*)  cat "$T/drive.list" 2>/dev/null; (cd "$SB_DIR" && ls server-*.tar.gz.gpg) ;;
        esac
        return 0
    }
}
_dec() { gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 3 -d "$1" 3<"$SB_KEY" 2>/dev/null; }

test_backup_makes_encrypted_file() {
    _sb_ready
    assert_true "run ok" sb_backup_run
    local f; f=$(ls "$SB_DIR"/server-*.tar.gz.gpg)
    assert_eq 1 "$(wc -l <<<"$f")" "one file"
    assert_true "name" grep -Eq "/server-.+-[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{4}\.tar\.gz\.gpg$" <<<"$f"
    assert_eq 600 "$(stat -c %a "$f")" "mode"
    assert_contains "$(_dec "$f" | tar -tzf -)" "./manifest" "decrypts to a tar with the manifest"
    assert_eq "" "$(ls -A "$SB_DIR" | grep -E '^\.work|\.part$')" "nothing left over"
    local k; k=$(cat "$SB_KEY")
    assert_not_contains "$(cat "$LOG_FILE" "$T/tg.log" 2>/dev/null)" "$k" "key never logged"
    assert_contains "$(cat "$STATE_DIR/server-last-backup")" " OK " "result"
}
test_backup_trims_local() {
    _sb_ready; SB_KEEP_LOCAL=3; mkdir -p "$SB_DIR"
    local d; for d in 01 02 03 04 05; do : >"$SB_DIR/server-x-2020-01-${d}_0300.tar.gz.gpg"; done
    sb_backup_run
    assert_eq 3 "$(ls "$SB_DIR" | grep -c '^server-')" "three kept"
    assert_false "oldest gone" test -e "$SB_DIR/server-x-2020-01-03_0300.tar.gz.gpg"
    assert_true "04 kept" test -e "$SB_DIR/server-x-2020-01-05_0300.tar.gz.gpg"
}
test_backup_uploads_and_trims_drive() {
    _sb_ready; _drive_on; SB_KEEP_DRIVE=14
    local i; for i in $(seq -w 1 16); do echo "server-x-2020-01-${i}_0300.tar.gz.gpg"; done >"$T/drive.list"
    assert_true "run ok" sb_backup_run
    assert_contains "$(cat "$T/rclone.log")" "copy $SB_DIR/server-" "uploaded"
    assert_contains "$(cat "$T/rclone.log")" "gdrive:server-manager/$(hostname)/server" "into the host folder"
    assert_eq 3 "$(grep -c deletefile "$T/rclone.log")" "three oldest removed"
    assert_contains "$(grep deletefile "$T/rclone.log")" "2020-01-01_0300" "oldest"
    assert_not_contains "$(grep deletefile "$T/rclone.log")" "2020-01-04_0300" "fourth kept"
    assert_contains "$(cat "$STATE_DIR/server-last-backup")" "Drive: OK" "result"
}
test_backup_drive_not_connected_still_ok() {
    _sb_ready
    assert_true "ok" sb_backup_run
    assert_contains "$(cat "$STATE_DIR/server-last-backup")" "Drive: not connected" "said"
}
test_backup_drive_failure_is_failed() {
    _sb_ready; _drive_on; _rclone_reply() { return 1; }
    assert_false "fails" sb_backup_run
    assert_contains "$(cat "$STATE_DIR/server-last-backup")" "Drive: FAILED" "said"
    assert_true "local copy kept" _has "$SB_DIR/server-*.tar.gz.gpg"
}
test_backup_partial_without_db() {
    _sb_ready; mkdir -p "$DB_DIR"; : >"$DB_COMPOSE"; db_state() { echo exited; }
    assert_false "rc 1" sb_backup_run
    assert_true "file made" _has "$SB_DIR/server-*.tar.gz.gpg"
    assert_contains "$(cat "$STATE_DIR/server-last-backup")" "PARTIAL: no database dump (PostgreSQL not running)" "result"
    assert_contains "$(cat "$T/tg.log")" "❌" "telegram fail"
}
test_timer_without_key_fails() {
    local out rc=0; out=$(sb_backup_cli 2>&1) || rc=$?
    assert_eq 1 "$rc" "rc"
    assert_contains "$out" "no backup key yet - open Server backup once" "said"
    assert_eq "" "$(ls -A "$SB_DIR" 2>/dev/null)" "nothing written"
}
test_schedule_writes_timer() {
    sb_load
    sb_schedule_set 03:30
    assert_contains "$(cat "$SB_UNIT_DIR/$SB_UNIT.timer")" "OnCalendar=*-*-* 03:30:00" "timer"
    assert_contains "$(cat "$SB_UNIT_DIR/$SB_UNIT.service")" "--server-backup" "service"
    sb_load; assert_eq 03:30 "$SB_SCHEDULE" "saved"
    sb_schedule_set off
    assert_false "timer gone" test -e "$SB_UNIT_DIR/$SB_UNIT.timer"
    assert_false "service gone" test -e "$SB_UNIT_DIR/$SB_UNIT.service"
    assert_false "bad time" sb_schedule_set 3:3
}

test_collect_db_waits_for_database_lock() {
    mkdir -p "$DB_DIR"; : >"$DB_COMPOSE"
    db_state() { echo healthy; }; db_list_dbs() { echo shop; }
    db_backup_one() { local f="$DB_BACKUP_DIR/${1}_x.dump"; echo dump >"$f"; echo "$f"; }
    ( flock 9; sleep 4 ) 9>>"$STATE_DIR/db-backup.lock" &
    sleep 0.5
    local w=$T/w; mkdir "$w"; SB_DB_LOCK_WAIT=1 sb_collect "$w"
    assert_eq "a database backup or restore is running" "$SB_DB_NOTE" "waited, then gave up"
    assert_false "no dump" test -e "$w/db"
    wait
}

# --- Task 3: open a backup ---------------------------------------------------------
_made() { _sb_ready; sb_backup_run >/dev/null; ls "$SB_DIR"/server-*.tar.gz.gpg | head -n1; }
_fmtkey() { sed -E 's/(....)/\1-/g; s/-$//' "$SB_KEY" | tr 'A-Z' 'a-z'; }

test_open_roundtrip() {
    local f d=$T/open; f=$(_made); mkdir -m 700 "$d"
    assert_true "opens" sb_open "$f" "$(_fmtkey)" "$d"
    assert_eq "$(hostname)" "$(sb_manifest "$d" HOST)" "manifest"
    assert_eq a "$(cat "$d/tool/alerts.conf")" "tool back"
}
test_open_wrong_key() {
    local f d=$T/open; f=$(_made); mkdir -m 700 "$d"
    assert_false "refused" sb_open "$f" "AAAA-BBBB" "$d"
    assert_eq "wrong key or damaged file" "$SB_REASON" "reason"
    assert_eq "" "$(ls -A "$d")" "nothing left"
}
test_open_truncated() {
    local f d=$T/open; f=$(_made); mkdir -m 700 "$d"
    truncate -s $(( $(stat -c %s "$f") / 2 )) "$f"
    assert_false "refused" sb_open "$f" "$(cat "$SB_KEY")" "$d"
    assert_eq "wrong key or damaged file" "$SB_REASON" "reason"
    assert_eq "" "$(ls -A "$d")" "nothing left"
}
test_open_not_a_backup() {
    local d=$T/open w=$T/w; mkdir -m 700 "$d" "$w"; _sb_ready; echo x >"$w/x"
    tar -czf - -C "$w" . | gpg --batch --quiet --pinentry-mode loopback --symmetric --passphrase-fd 3 -o "$T/x.gpg" 3<"$SB_KEY"
    assert_false "refused" sb_open "$T/x.gpg" "$(cat "$SB_KEY")" "$d"
    assert_eq "not a server backup" "$SB_REASON" "reason"
}
test_open_newer_version_refused() {
    local f d=$T/open; VERSION=99.0.0; f=$(_made); VERSION=1.4.1; mkdir -m 700 "$d"
    assert_false "refused" sb_open "$f" "$(cat "$SB_KEY")" "$d"
    assert_contains "$SB_REASON" "made by a newer version (99.0.0) - run Updates first" "reason"
    VERSION=1.10.0; f=$(_made); VERSION=1.9.0
    assert_false "1.10 is newer than 1.9" sb_open "$f" "$(cat "$SB_KEY")" "$d"
}
test_os_differs() {
    local d=$T/m; mkdir "$d"
    printf 'OS_ID=ubuntu\nOS_VERSION=22.04\n' >"$d/manifest"
    assert_true "differs" sb_os_differs "$d"
    printf 'OS_ID=ubuntu\nOS_VERSION=24.04\n' >"$d/manifest"
    assert_false "same" sb_os_differs "$d"
}
test_drive_get() {
    _rclone_reply() { [[ $1 == --config && $3 == copyto ]] && echo data >"${!#}"; return 0; }
    assert_true "got" sb_drive_get oldbox server-oldbox-2026-01-01_0300.tar.gz.gpg "$T/f"
    assert_contains "$(cat "$T/rclone.log")" "gdrive:server-manager/oldbox/server/server-oldbox-2026-01-01_0300.tar.gz.gpg" "path"
}

# --- Task 4: restore settings and hostname -----------------------------------------------
_bk() { # a backup folder with tool/ settings from host oldbox
    B=$T/bk; mkdir -p "$B/tool/apps/web" "$B/tool/postgres" "$B/state"
    printf 'SB_FORMAT=1\nHOST=oldbox\nPARTS=tool state\nALERTS=%s\n' "${1:-off}" >"$B/manifest"
    echo a >"$B/tool/alerts.conf"; echo OLD >"$B/tool/rclone.conf"; echo app >"$B/tool/apps/web/app.conf"
    echo compose >"$B/tool/postgres/compose.yml"
    printf 'DB_SCHEDULE=02:00\nDB_DRIVE_DIR=server-manager/oldbox/postgres\n' >"$B/tool/postgres/settings.conf"
    echo hist >"$B/state/deploy-history.log"
}
test_in_use_detection() {
    rm -rf "$CONF_DIR"; mkdir -p "$CONF_DIR"
    assert_false "empty" sb_server_in_use
    echo x >"$CONF_DIR/rclone.conf"; echo k >"$CONF_DIR/backup.key"
    assert_false "only Drive + key" sb_server_in_use
    echo a >"$CONF_DIR/alerts.conf"
    assert_true "has settings" sb_server_in_use
    rm "$CONF_DIR/alerts.conf"; mkdir -p "$DB_DATA"; echo x >"$DB_DATA/PG_VERSION"
    assert_true "has a database" sb_server_in_use
}
test_save_current() {
    echo a >"$CONF_DIR/alerts.conf"
    local p; p=$(sb_save_current)
    assert_true "saved" test -s "$p"
    assert_eq 600 "$(stat -c %a "$p")" "mode"
    assert_contains "$(tar -tzf "$p")" "alerts.conf" "content"
}
test_restore_tool_modes_and_key() {
    _bk; chmod 644 "$B/tool/alerts.conf"
    sb_restore_tool "$B" "k7qm-$(printf 'A%.0s' {1..28})" 1 >/dev/null
    assert_eq 600 "$(stat -c %a "$CONF_DIR/alerts.conf")" "file mode"
    assert_eq 700 "$(stat -c %a "$CONF_DIR/apps/web")" "folder mode"
    assert_eq "K7QM$(printf 'A%.0s' {1..28})" "$(cat "$SB_KEY")" "key"
    assert_eq 600 "$(stat -c %a "$SB_KEY")" "key mode"
    assert_eq hist "$(cat "$STATE_DIR/deploy-history.log")" "history back"
}
test_restore_tool_keeps_working_drive() {
    _bk; printf '[gdrive]\nNEW\n' >"$DB_RCLONE_CONF"
    sb_restore_tool "$B" KEY 1 >/dev/null
    assert_contains "$(cat "$DB_RCLONE_CONF")" NEW "current Drive link kept"
}
test_restore_tool_takes_drive_when_none() {
    _bk
    sb_restore_tool "$B" KEY 1 >/dev/null
    assert_eq OLD "$(cat "$DB_RCLONE_CONF")" "restored"
}
test_restore_tool_without_db_skips_postgres() {
    _bk; db_schedule_set() { echo "db_schedule_set $*" >>"$T/cmd.log"; }
    sb_restore_tool "$B" KEY 0 >/dev/null
    assert_false "no postgres" test -e "$CONF_DIR/postgres"
    assert_false "no DB timer" grep -q db_schedule_set "$T/cmd.log"
}
test_restore_tool_rewrites_drive_dir() {
    _bk; SB_HOST_TAKEN=no
    sb_restore_tool "$B" KEY 1 >/dev/null
    assert_contains "$(cat "$CONF_DIR/postgres/settings.conf")" "DB_DRIVE_DIR=server-manager/$(hostname)/postgres" "rewritten"
}
test_restore_tool_keeps_drive_dir_when_name_taken() {
    _bk; SB_HOST_TAKEN=yes
    sb_restore_tool "$B" KEY 1 >/dev/null
    assert_contains "$(cat "$CONF_DIR/postgres/settings.conf")" "DB_DRIVE_DIR=server-manager/oldbox/postgres" "kept"
}
test_restore_tool_recreates_timers() {
    _bk on; printf 'SB_SCHEDULE=03:30\n' >"$B/tool/backup.conf"
    alerts_enable() { echo "alerts_enable" >>"$T/cmd.log"; }
    db_schedule_set() { echo "db_schedule_set $*" >>"$T/cmd.log"; }
    sb_schedule_set() { echo "sb_schedule_set $*" >>"$T/cmd.log"; }
    local out; out=$(sb_restore_tool "$B" KEY 1)
    assert_contains "$(cat "$T/cmd.log")" "alerts_enable" "alerts"
    assert_contains "$(cat "$T/cmd.log")" "db_schedule_set 02:00" "db timer"
    assert_contains "$(cat "$T/cmd.log")" "sb_schedule_set 03:30" "backup timer"
    assert_contains "$out" "ok      settings of this tool" "line"
}
test_hostname_set() {
    printf '127.0.0.1\tlocalhost\n127.0.1.1\tnewbox\n' >"$SB_ROOT/etc/hosts"
    hostname_set oldbox
    assert_contains "$(cat "$T/cmd.log")" "hostnamectl set-hostname oldbox" "set"
    assert_contains "$(cat "$SB_ROOT/etc/hosts")" "127.0.1.1	oldbox" "hosts"
    assert_not_contains "$(cat "$SB_ROOT/etc/hosts")" "newbox" "old line replaced"
}
test_restore_hostname_answers() {
    _bk; hostname_set() { echo "hostname_set $*" >>"$T/cmd.log"; }
    assert_contains "$(sb_restore_hostname "$B" yes)" "ok      hostname oldbox" "yes"
    sb_restore_hostname "$B" yes >/dev/null; assert_eq yes "$SB_HOST_TAKEN" "taken"
    sb_restore_hostname "$B" no >/dev/null; assert_eq no "$SB_HOST_TAKEN" "kept"
    assert_eq 2 "$(grep -c 'hostname_set oldbox' "$T/cmd.log")" "called only for yes"
}

# --- Task 5: restore users, system settings, firewall --------------------------------
_bku() { # backup folder with users/
    B=$T/bk; mkdir -p "$B/users/keys" "$B/users/sudo"
    printf 'alice|/bin/bash|Alice|$6$hash|sudo\nbob|/bin/bash|Bob|$6$bobhash|\n' >"$B/users/users.txt"
    : >"$B/users/groups.txt"
    echo "groupx:x:27:" >>"$T/group"; echo "sudo:x:27:" >>"$T/group"
}
_bks() { # backup folder with system/ files: _bks <abs path> <content>
    B=${B:-$T/bk}; mkdir -p "$B/system/files$(dirname "$1")"; printf '%s\n' "$2" >"$B/system/files$1"
    [[ -f $B/system/settings.txt ]] || : >"$B/system/settings.txt"
}
_ssh_d=/etc/ssh/sshd_config.d

test_restore_users_creates_missing() {
    _bku; echo "ssh-ed25519 AAA alice" >"$B/users/keys/alice"
    local out; out=$(sb_restore_users "$B")
    assert_contains "$(cat "$T/cmd.log")" "useradd -m -s /bin/bash -c Alice -G sudo alice" "useradd"
    assert_contains "$(cat "$T/chpasswd.in")" 'alice:$6$hash' "hash on stdin"
    assert_not_contains "$(cat "$T/cmd.log")" '$6$' "no hash on a command line"
    assert_eq "ssh-ed25519 AAA alice" "$(cat "$SB_ROOT/home/alice/.ssh/authorized_keys")" "key"
    assert_contains "$out" "ok      user alice" "line"
}
test_restore_users_existing_keeps_password_adds_keys() {
    _bku; _user bob 1001 Bob ""; _key bob "key-A"
    printf 'key-A\nkey-B\n' >"$B/users/keys/bob"
    sb_restore_users "$B" >/dev/null
    assert_eq "key-A key-B" "$(paste -sd' ' "$SB_ROOT/home/bob/.ssh/authorized_keys")" "A once, then B"
    assert_not_contains "$(cat "$T/chpasswd.in" 2>/dev/null)" "bob:" "bob's password untouched"
    assert_not_contains "$(cat "$T/cmd.log")" "useradd -m -s /bin/bash -c Bob" "not created again"
}
test_restore_users_creates_groups_first() {
    _bku; echo "devs|alice" >"$B/users/groups.txt"
    sb_restore_users "$B" >/dev/null
    assert_eq "groupadd devs" "$(grep -m1 -E '^(groupadd|useradd)' "$T/cmd.log")" "group before users"
}
test_restore_sudo_needs_visudo() {
    _bku; echo "alice ALL=(ALL) ALL" >"$B/users/sudo/server-manager-alice"; echo bad >"$B/users/sudo/server-manager-x"
    _visudo_reply() { [[ $2 != *server-manager-x ]]; }
    local out; out=$(sb_restore_users "$B")
    assert_eq 440 "$(stat -c %a "$SB_ROOT/etc/sudoers.d/server-manager-alice")" "good file, mode"
    assert_false "bad not copied" test -e "$SB_ROOT/etc/sudoers.d/server-manager-x"
    assert_contains "$out" "FAILED  sudo server-manager-x" "said"
}
test_ssh_guard_skips_lockout() {
    _bks "$_ssh_d/01-server-manager-root.conf" "PermitRootLogin no"
    _bks "$_ssh_d/02-server-manager-auth.conf" "PasswordAuthentication no"
    local out; out=$(sb_restore_system "$B")
    assert_false "root not turned off" test -e "$SB_ROOT$_ssh_d/01-server-manager-root.conf"
    assert_false "password not turned off" test -e "$SB_ROOT$_ssh_d/02-server-manager-auth.conf"
    assert_contains "$out" "skipped SSH root login off" "root line"
    assert_contains "$out" "skipped SSH password login off" "password line"
}
test_ssh_guard_allows_with_safe_admin() {
    _user alice 1000 Alice "sudo"; _key alice "ssh-ed25519 AAA"
    _bks "$_ssh_d/01-server-manager-root.conf" "PermitRootLogin no"
    _bks "$_ssh_d/02-server-manager-auth.conf" "PasswordAuthentication no"
    sb_restore_system "$B" >/dev/null
    assert_true "root off" test -e "$SB_ROOT$_ssh_d/01-server-manager-root.conf"
    assert_true "password off" test -e "$SB_ROOT$_ssh_d/02-server-manager-auth.conf"
}
test_ssh_port_needs_yes() {
    ssh_ports() { echo 22; }; port_listening() { return 0; }; ssh_restart() { :; }
    _bks "$_ssh_d/00-server-manager-port.conf" "Port 2222"
    ANSWERS=no sb_restore_system "$B" >/dev/null
    assert_false "no" test -e "$SB_ROOT$_ssh_d/00-server-manager-port.conf"
    assert_contains "$(cat "$T/ui.log")" "lets port 2222 in, or you will be locked out" "warned"
    rm -f "$T/answers"; ANSWERS=yes sb_restore_system "$B" >/dev/null
    assert_true "yes" test -e "$SB_ROOT$_ssh_d/00-server-manager-port.conf"
}
test_ssh_bad_dropin_removed() {
    _bks "$_ssh_d/03-server-manager-harden.conf" "Bogus yes"
    _sshd_reply() { return 1; }
    local out; out=$(sb_restore_system "$B")
    assert_false "removed again" test -e "$SB_ROOT$_ssh_d/03-server-manager-harden.conf"
    assert_contains "$out" "FAILED  SSH 03-server-manager-harden.conf" "said"
}
test_ssh_bad_dropin_puts_old_back() {
    mkdir -p "$SB_ROOT$_ssh_d"; echo "Ciphers old" >"$SB_ROOT$_ssh_d/03-server-manager-harden.conf"
    _bks "$_ssh_d/03-server-manager-harden.conf" "Bogus yes"
    _sshd_reply() { return 1; }
    sb_restore_system "$B" >/dev/null
    assert_eq "Ciphers old" "$(cat "$SB_ROOT$_ssh_d/03-server-manager-harden.conf")" "old one back"
}
test_denyusers_spares_current_user() {
    _bku
    _bks "$_ssh_d/99-server-manager-deny.conf" "DenyUsers ubuntu mallory bob"
    printf 'mallory|/bin/bash|M|x|\n' >>"$B/users/users.txt"
    SUDO_USER=ubuntu; ADMIN=ubuntu; printf 'bob|/bin/bash|Bob|x|\n' >/dev/null
    sb_restore_system "$B" >/dev/null
    assert_eq "DenyUsers mallory bob" "$(grep DenyUsers "$SB_ROOT$_ssh_d/99-server-manager-deny.conf")" "ubuntu dropped"
}
test_denyusers_drops_names_new_server_only() {
    _bku; _user ubuntu2 1005 U ""
    _bks "$_ssh_d/99-server-manager-deny.conf" "DenyUsers ubuntu2 mallory"
    SUDO_USER=root ADMIN=root
    sb_restore_system "$B" >/dev/null
    assert_false "nobody left" grep -q "ubuntu2\|mallory" "$SB_ROOT$_ssh_d/99-server-manager-deny.conf"
}
test_restore_system_copies_and_reloads() {
    _bks /etc/sysctl.d/90-server-manager-bbr.conf "net.core.default_qdisc=fq"
    _bks /etc/systemd/journald.conf.d/90-server-manager.conf "[Journal]"
    printf 'TZ=Asia/Bangkok\n' >"$B/system/settings.txt"
    sb_restore_system "$B" >/dev/null
    assert_true "copied" test -f "$SB_ROOT/etc/sysctl.d/90-server-manager-bbr.conf"
    assert_contains "$(cat "$T/cmd.log")" "timedatectl set-timezone Asia/Bangkok" "tz"
    assert_contains "$(cat "$T/cmd.log")" "sysctl --system" "sysctl"
    assert_contains "$(cat "$T/cmd.log")" "systemctl restart systemd-journald" "journald"
}
test_restore_system_holds_daemon_json() {
    _bks /etc/docker/daemon.json '{"log-driver":"json-file"}'
    _sb_have_docker() { return 1; }
    sb_restore_system "$B" >/dev/null
    assert_false "not written" test -e "$SB_ROOT/etc/docker/daemon.json"
    assert_eq "$B/system/files/etc/docker/daemon.json" "$SB_HELD_DAEMON_JSON" "held"
}
test_restore_system_writes_daemon_json_when_docker() {
    _bks /etc/docker/daemon.json '{"log-driver":"json-file"}'
    _sb_have_docker() { return 0; }
    sb_restore_system "$B" >/dev/null
    assert_true "written" test -f "$SB_ROOT/etc/docker/daemon.json"
    assert_contains "$(cat "$T/cmd.log")" "systemctl restart docker" "restarted"
}
test_restore_firewall_allows_ssh_first() {
    B=$T/bk; mkdir -p "$B/firewall"; echo r4 >"$B/firewall/user.rules"; echo ENABLED=yes >"$B/firewall/ufw.conf"
    _ufw_have() { return 0; }; ssh_ports() { echo 2222; }
    sb_restore_firewall "$B" >/dev/null
    assert_eq r4 "$(cat "$SB_ROOT/etc/ufw/user.rules")" "rules back"
    local l; l=$(grep '^ufw' "$T/cmd.log" | paste -sd'|' -)
    assert_contains "$l" "ufw allow 2222/tcp|ufw --force enable" "ssh allowed, then on"
}
test_restore_firewall_off_stays_off() {
    B=$T/bk; mkdir -p "$B/firewall"; echo ENABLED=no >"$B/firewall/ufw.conf"
    _ufw_have() { return 0; }; ssh_ports() { echo 22; }
    sb_restore_firewall "$B" >/dev/null
    assert_not_contains "$(cat "$T/cmd.log")" "enable" "not turned on"
}

# --- Task 6: databases, tunnel, what is left ------------------------------------------
_bkd() { B=$T/bk; mkdir -p "$B/db"; echo dump >"$B/db/shop.dump"; echo "CREATE ROLE shop;" >"$B/db/_roles.sql"; }
_spies_db() {
    _sb_have_docker() { return 0; }
    db_wait_healthy() { return 0; }
    db_restore() { echo "db_restore ${1##*/} $2" >>"$T/cmd.log"; }
    db_install() { echo "db_install" >>"$T/cmd.log"; }
}
test_restore_db_uses_restored_settings() {
    _bkd; _spies_db; mkdir -p "$DB_DIR"; echo "services: {}" >"$DB_COMPOSE"; echo "POSTGRES_PASSWORD=x" >"$DB_ENV"
    local out; out=$(sb_restore_db "$B")
    assert_contains "$(cat "$T/docker.log")" "compose --project-directory $DB_DIR -f $DB_COMPOSE up -d" "started from restored settings"
    assert_contains "$(cat "$T/docker.log")" "psql -U postgres" "roles"
    assert_contains "$(cat "$T/docker.stdin")" "CREATE ROLE shop;" "roles on stdin"
    assert_contains "$(cat "$T/cmd.log")" "db_restore shop.dump shop" "database restored"
    assert_not_contains "$(cat "$T/cmd.log")" "db_install" "not a fresh install"
    assert_contains "$out" "ok      database shop" "line"
}
test_restore_db_fresh_without_settings() {
    _bkd; _spies_db
    sb_restore_db "$B" >/dev/null
    assert_contains "$(cat "$T/cmd.log")" "db_install" "fresh install"
}
test_restore_db_installs_docker_first() {
    _bkd; _spies_db; _sb_have_docker() { return 1; }
    docker_install() { echo "docker_install $*" >>"$T/cmd.log"; return 1; }
    local out; out=$(sb_restore_db "$B")
    assert_contains "$(cat "$T/cmd.log")" "docker_install Restore Server backup > Restore" "asked to install"
    assert_contains "$out" "FAILED  databases - Docker is not installed" "said"
    assert_not_contains "$(cat "$T/cmd.log")" "db_restore" "nothing restored"
}
test_restore_db_writes_held_daemon_json() {
    _bkd; _spies_db; mkdir -p "$DB_DIR"; : >"$DB_COMPOSE"
    echo '{"log-driver":"json-file"}' >"$T/held.json"; SB_HELD_DAEMON_JSON=$T/held.json
    sb_restore_db "$B" >/dev/null
    assert_eq '{"log-driver":"json-file"}' "$(cat "$SB_ROOT/etc/docker/daemon.json")" "written"
    local l; l=$(cat "$T/cmd.log" "$T/docker.log")
    assert_contains "$(cat "$T/cmd.log")" "systemctl restart docker" "docker restarted"
    assert_eq "" "$SB_HELD_DAEMON_JSON" "no longer held"
}
test_tunnel_skipped_when_not_connected() {
    dp_cf_ready() { return 1; }
    assert_contains "$(sb_restore_tunnel)" "skipped Cloudflare tunnel" "skipped"
}
test_tunnel_started() {
    dp_cf_ready() { return 0; }; _sb_have_docker() { return 0; }
    mkdir -p "$DP_CFD_DIR"; : >"$DP_CFD_DIR/compose.yml"
    assert_contains "$(sb_restore_tunnel)" "ok      Cloudflare tunnel" "started"
    assert_contains "$(cat "$T/docker.log")" "-f $DP_CFD_DIR/compose.yml up -d" "compose up"
}
test_todo_lists_runners_and_failures() {
    mkdir -p "$DP_APPS_DIR/web" "$DP_APPS_DIR/api"
    printf 'APP_REPO=me/web\nAPP_MODE=private\n' >"$DP_APPS_DIR/web/app.conf"
    printf 'APP_REPO=me/api\nAPP_MODE=public\n' >"$DP_APPS_DIR/api/app.conf"
    local t; t=$(sb_todo_text "$(printf 'ok      users\nFAILED  firewall - x\n')")
    assert_contains "$t" "Tailscale" "tailscale"
    assert_contains "$t" "web: Deploy > Apps > Edit app" "runner web"
    assert_contains "$t" "api: Deploy > Apps > Edit app" "runner api"
    assert_contains "$t" "FAILED  firewall - x" "failure repeated"
    assert_not_contains "$t" "ok      users" "ok lines not repeated"
    assert_contains "$t" "Docker volumes" "volumes note"
    assert_contains "$t" "Turn the old server off" "old server"
    assert_eq "$t" "$(cat "$STATE_DIR/restore-todo.txt")" "saved"
}
test_todo_without_private_apps_has_no_tailscale() {
    assert_not_contains "$(sb_todo_text "")" "Tailscale" "no tailscale"
}

# --- Task 7: menu and restore flow ----------------------------------------------------
test_first_key_needs_yes() {
    ANSWERS=no
    assert_false "refused" sb_key_first_time
    assert_false "no key left" test -e "$SB_KEY"
}
test_first_key_yes_keeps_and_shows_it() {
    ANSWERS=yes
    assert_true "kept" sb_key_first_time
    assert_true "key" sb_key_have
    assert_contains "$(cat "$T/ui.log")" "$(sb_key_show)" "shown in groups"
    assert_contains "$(cat "$T/ui.log")" "not this server" "warned"
}
_flow_spies() {
    sb_open() { printf 'SB_FORMAT=1\nHOST=oldbox\nDATE=2026-12-26 03:30\nTOOL_VERSION=1.4.1\nPARTS=tool users system firewall db\n' >"$3/manifest"
                [[ $(cat "$T/open.count" 2>/dev/null) == fail1 ]] && { : >"$T/open.count"; SB_REASON="wrong key or damaged file"; return 1; }
                echo "open $1 $2" >>"$T/calls"; }
    sb_os_differs() { return 1; }
    sb_server_in_use() { return 1; }
    sb_save_current() { echo "save" >>"$T/calls"; echo "$T/saved.tgz"; }
    local p
    for p in hostname tool users system firewall db tunnel; do
        eval "sb_restore_$p() { echo $p >>\"\$T/calls\"; echo \"ok      $p\"; }"
    done
    sb_todo_text() { echo todo; }
    echo x >"$T/b.gpg"
}
test_restore_flow_order() {
    _flow_spies; dp_cf_ready() { return 0; }
    ANSWERS=$(printf 'file\n%s\nKEY\nyes\nyes\ntool users system firewall db tunnel' "$T/b.gpg")
    sb_restore_flow
    assert_eq "open $T/b.gpg KEY hostname tool users system firewall db tunnel" "$(paste -sd' ' "$T/calls")" "order"
    assert_contains "$(cat "$T/ui.log")" "oldbox" "summary names the old server"
    assert_contains "$(cat "$T/ui.log")" "TEXT What's left" "to-do shown"
}
test_restore_flow_used_server_needs_yes() {
    _flow_spies; sb_server_in_use() { return 0; }
    ANSWERS=$(printf 'file\n%s\nKEY\nyes\nno' "$T/b.gpg")
    sb_restore_flow
    assert_eq "open $T/b.gpg KEY" "$(paste -sd' ' "$T/calls")" "nothing restored"
}
test_restore_flow_used_server_saves_first() {
    _flow_spies; sb_server_in_use() { return 0; }
    ANSWERS=$(printf 'file\n%s\nKEY\nyes\nyes\nyes\ntool' "$T/b.gpg")
    sb_restore_flow
    assert_eq "open $T/b.gpg KEY save hostname tool" "$(paste -sd' ' "$T/calls")" "saved, then restored"
}
test_restore_flow_wrong_key_asks_again() {
    _flow_spies; echo fail1 >"$T/open.count"
    ANSWERS=$(printf 'file\n%s\nBAD\nGOOD\nyes\nno\ntool' "$T/b.gpg")
    sb_restore_flow
    assert_contains "$(cat "$T/ui.log")" "wrong key or damaged file" "said"
    assert_contains "$(paste -sd' ' "$T/calls")" "open $T/b.gpg GOOD" "second key used"
}
test_restore_flow_unticked_part_skipped() {
    _flow_spies
    ANSWERS=$(printf 'file\n%s\nKEY\nyes\nyes\nusers' "$T/b.gpg")
    sb_restore_flow
    assert_eq "open $T/b.gpg KEY hostname users" "$(paste -sd' ' "$T/calls")" "only users"
}

test_restore_flow_hostname_answer_reaches_tool_step() {
    _flow_spies; unset -f sb_restore_hostname; source /src/lib/modules/48-backup/restore.sh
    sb_restore_tool() { echo "tool host_taken=$SB_HOST_TAKEN" >>"$T/calls"; }
    ANSWERS=$(printf 'file\n%s\nKEY\nyes\nno\ntool' "$T/b.gpg")
    sb_restore_flow
    assert_contains "$(cat "$T/calls")" "tool host_taken=no" "tool step saw the answer"
}

# --- final review fixes ------------------------------------------------------------
test_pick_from_drive_on_fresh_server() {   # C1
    db_drive_ready() { [[ -f $T/connected ]]; }
    db_drive_connect() { echo "Installing rclone ..."; touch "$T/connected"; }
    sb_drive_hosts() { echo oldbox; }; sb_drive_list() { echo server-oldbox-2026-01-01_0300.tar.gz.gpg; }
    sb_drive_get() { echo data >"$3"; }
    ANSWERS=$(printf 'drive\noldbox\nserver-oldbox-2026-01-01_0300.tar.gz.gpg')
    _sb_pick_file "$T" >/dev/null
    assert_eq "$T/server-oldbox-2026-01-01_0300.tar.gz.gpg" "$SB_PICKED" "only the path, no install output"
}
test_ssh_port_keeps_current_port() {   # C2
    _bks "$_ssh_d/00-server-manager-port.conf" "Port 2222"
    ssh_ports() { echo 22; }; port_listening() { return 0; }
    ssh_restart() { echo "ssh_restart" >>"$T/cmd.log"; }
    local out; out=$(ANSWERS=yes sb_restore_system "$B")
    local f; f=$(cat "$SB_ROOT$_ssh_d/00-server-manager-port.conf")
    assert_contains "$f" "Port 2222" "new port"
    assert_contains "$f" "Port 22" "current port kept"
    assert_contains "$(cat "$T/cmd.log")" "ssh_restart" "restarted (socket activation needs it)"
    assert_contains "$out" "SSH Manager" "says how to drop the old port"
}
test_ssh_port_not_listening_rolls_back() {   # C2
    _bks "$_ssh_d/00-server-manager-port.conf" "Port 2222"
    ssh_ports() { echo 22; }; port_listening() { [[ $1 == 22 ]]; }
    ssh_restart() { echo "ssh_restart" >>"$T/cmd.log"; }
    local out; out=$(ANSWERS=yes sb_restore_system "$B")
    assert_false "taken back" test -e "$SB_ROOT$_ssh_d/00-server-manager-port.conf"
    assert_contains "$out" "FAILED  SSH port 2222" "said"
    assert_eq 2 "$(grep -c ssh_restart "$T/cmd.log")" "restarted again on the old port"
}
test_restore_db_screens_stay_visible() {   # I1
    _bkd; _spies_db; mkdir -p "$DB_DIR"; : >"$DB_COMPOSE"
    db_restore() { echo "SCREEN"; }
    local out; out=$(sb_restore_db "$B" 2>"$T/err")
    assert_not_contains "$out" "SCREEN" "not mixed into the result lines"
    assert_contains "$(cat "$T/err")" "SCREEN" "still on the terminal"
}
test_docker_install_screen_stays_visible() {   # I1
    _bkd; _spies_db; _sb_have_docker() { return 1; }
    docker_install() { echo "Press Enter to continue..."; return 1; }
    sb_restore_db "$B" >/dev/null 2>"$T/err"
    assert_contains "$(cat "$T/err")" "Press Enter" "visible"
}
test_key_never_on_a_command_line() {   # I2
    ui_msg()   { printf 'MSG %s\n%s\n' "$1" "$2" >>"$T/args.log"; }
    ui_yesno() { printf 'YESNO %s\n%s\n' "$1" "$2" >>"$T/args.log"; [[ $(_answer) == yes ]]; }
    ui_text()  { echo "TEXT $1" >>"$T/ui.log"; cat >>"$T/ui.log"; }
    ANSWERS=yes sb_key_first_time
    assert_not_contains "$(cat "$T/args.log")" "$(cat "$SB_KEY")" "not in dialog arguments (raw)"
    assert_not_contains "$(cat "$T/args.log")" "$(sb_key_show)" "not in dialog arguments (grouped)"
    assert_contains "$(cat "$T/ui.log")" "$(sb_key_show)" "shown from a file"
}
test_ssh_guard_ignores_users_being_denied() {   # I3
    _user ubuntu 1000 U "sudo"; _key ubuntu "ssh-ed25519 AAA"
    B=$T/bk; mkdir -p "$B/users"; printf 'ubuntu|/bin/bash|U|x|\n' >"$B/users/users.txt"
    _bks "$_ssh_d/01-server-manager-root.conf" "PermitRootLogin no"
    _bks "$_ssh_d/99-server-manager-deny.conf" "DenyUsers ubuntu"
    SUDO_USER="" ADMIN=root
    local out; out=$(sb_restore_system "$B")
    assert_false "root login not turned off" test -e "$SB_ROOT$_ssh_d/01-server-manager-root.conf"
    assert_contains "$out" "skipped SSH root login off" "said"
}
test_gpg_installed_when_missing() {   # I4
    _sb_have_gpg() { [[ -f $T/gpg-in ]]; }
    _apt_get_reply() { [[ $* == *gnupg* ]] && touch "$T/gpg-in"; return 0; }
    assert_true "installed" sb_need_gpg
    assert_contains "$(cat "$T/cmd.log")" "install -y gnupg" "apt"
}
test_open_says_when_gpg_missing() {   # I4
    _sb_have_gpg() { return 1; }
    mkdir -m 700 "$T/o"; echo x >"$T/f"
    assert_false "refused" sb_open "$T/f" KEY "$T/o"
    assert_eq "gpg could not be installed (apt-get install gnupg)" "$SB_REASON" "reason"
}
test_backup_says_when_gpg_missing() {   # I4
    _sb_ready; _sb_have_gpg() { return 1; }
    assert_false "fails" sb_backup_run
    assert_contains "$(cat "$STATE_DIR/server-last-backup")" "gpg could not be installed" "reason"
}
test_apt_waits_for_the_lock() {   # re-graded minor: apt lock right after a cloud server boots
    B=$T/bk; mkdir -p "$B/firewall"; echo ENABLED=no >"$B/firewall/ufw.conf"
    _ufw_have() { [[ -f $T/ufw-in ]]; }; _apt_get_reply() { touch "$T/ufw-in"; }; ssh_ports() { echo 22; }
    sb_restore_firewall "$B" >/dev/null
    assert_contains "$(cat "$T/cmd.log")" "DPkg::Lock::Timeout=300" "waits for the apt lock"
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
