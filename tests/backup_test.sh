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
    docker() { echo "docker $*" >>"$T/docker.log"; _docker_reply "$@"; }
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

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
