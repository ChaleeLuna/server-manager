#!/usr/bin/env bash
# Tests for the questions that are answered from a list (choose ...) in every module but
# Deploy - run with tests/run.sh (Docker). ui_menu notes what it offers and gives the next
# answer of ANSWERS; an empty answer is Cancel.
# shellcheck disable=SC2030,SC2031,SC1090,SC1091,SC2034,SC2329
source /src/tests/assert.sh

setup_env() {
    T=$(mktemp -d)
    source /src/lib/core.sh
    CONF_DIR=$T/etc STATE_DIR=$T/state LOG_FILE=$T/sm.log; mkdir -p "$CONF_DIR" "$STATE_DIR"
    local f; for f in /src/lib/ui.sh /src/lib/shared/*.sh /src/lib/modules/*/module.sh; do source "$f"; done
    _answer() { [[ -f $T/answers ]] || printf '%s\n' "${ANSWERS:-}" >"$T/answers"
        local a; a=$(head -n1 "$T/answers"); sed -i 1d "$T/answers"; [[ -n $a ]] || return 1; printf '%s' "$a"; }
    ui_menu()  { echo "MENU $1: $2" >>"$T/ui.log"; shift 2; printf '%s|' "$@" >>"$T/menu"; echo "@${UI_DEFAULT:-}" >>"$T/menu"; _answer; }
    ui_input() { echo "INPUT $2" >>"$T/ui.log"; _answer; }
    ui_msg()   { echo "MSG $2" >>"$T/ui.log"; }
    ui_text()  { cat >>"$T/ui.log"; }
    ui_info()  { :; }
    ui_yesno() { [[ $(_answer) == yes ]]; }
    run()      { echo "$*" >>"$T/run"; }
    touch "$T/ui.log" "$T/run"
}
_menu() { sed -n "${1}p" "$T/menu"; }

# --- database ---
test_db_user_picks_a_database() {
    db_valid_name x || return; db_db_exists() { return 1; }; db_list_dbs() { printf 'blog\nshop\n'; }
    db_create_user() { echo "$1 $2" >"$T/made"; }; db_conn_text() { :; }
    ANSWERS=$'create\nnewapp\nblog\n' ; db_users_menu
    assert_eq "newapp blog" "$(cat "$T/made")" "existing one"
    assert_contains "$(_menu 2)" "newapp|a new database" "its own first"; assert_contains "$(_menu 2)" "|shop|exists" "the others"
}
test_db_user_bad_name_asks_nothing_more() {
    db_db_exists() { echo "$1" >"$T/asked"; }; ANSWERS=$'create\nx;drop\n'; db_users_menu
    assert_false "not used in SQL" test -e "$T/asked"; assert_contains "$(cat "$T/ui.log")" "small letters" "told why"
}
_hub() { curl() { printf '{"results":['; printf '{"name":"%s"},' 17 17.10 17.9 17.9-alpine 17.10-alpine 17.4 17.10-bookworm; printf '{"name":"latest"}]}'; }; }
test_newer_images() {
    _hub; DB_IMAGE=postgres:17.4; assert_eq "postgres:17.10 postgres:17.9" "$(db_newer_images | xargs)" "numbers, not text"
    DB_IMAGE=postgres:17-alpine; assert_eq "postgres:17.10-alpine postgres:17.9-alpine" "$(db_newer_images | xargs)" "same kind"
    DB_IMAGE=postgres:17.10; assert_eq "" "$(db_newer_images)" "newest already"
    curl() { return 6; }; assert_false "no network" db_newer_images
}
test_upgrade_list_and_nothing_newer() {
    _hub; DB_IMAGE=postgres:17.4; db_backup_run() { return 0; }; db_upgrade_to() { echo "$1" >"$T/up"; }
    ANSWERS=$'postgres:17.10\nyes'; db_upgrade; assert_eq postgres:17.10 "$(cat "$T/up")" "chosen"
    DB_IMAGE=postgres:17.10; db_upgrade; assert_contains "$(cat "$T/ui.log")" "is the newest version" "said"
    curl() { return 6; }; rm "$T/answers"; ANSWERS=$'postgres:17.11\nyes'; db_upgrade; assert_eq postgres:17.11 "$(cat "$T/up")" "typed without a list"
}
test_db_schedule_and_keep() {
    db_schedule_set() { echo "$1" >"$T/at"; }; db_save() { echo "$DB_KEEP_LOCAL $DB_KEEP_DRIVE" >"$T/keep"; }
    DB_SCHEDULE=02:30 DB_KEEP_LOCAL=7 DB_KEEP_DRIVE=30; ANSWERS=$'other\n04:00'; db_schedule_menu; assert_eq 04:00 "$(cat "$T/at")" "time"
    assert_contains "$(_menu 2)" "@02:30" "cursor on the time it has"
    rm "$T/answers"; ANSWERS=$'keep\n14\n60'; db_schedule_menu; assert_eq "14 60" "$(cat "$T/keep")" "keep"
}
# --- server backup ---
test_server_schedule() {
    sb_schedule_set() { echo "$1" >"$T/at"; }; sb_key_have() { return 0; }; sb_save() { :; }
    SB_SCHEDULE=off SB_KEEP_LOCAL=3 SB_KEEP_DRIVE=30; ANSWERS=$'05:00\n7\n60'; _sb_schedule_menu
    assert_eq "05:00 7 60" "$(cat "$T/at") $SB_KEEP_LOCAL $SB_KEEP_DRIVE" "set"
    rm "$T/answers"; ANSWERS=off; _sb_schedule_menu; assert_eq off "$(cat "$T/at")" "off asks no counts"
}
test_restore_file_from_the_list() {
    SB_DIR=$T/sb SB_LOOK=$T/home; mkdir -p "$SB_DIR" "$T/home/me"
    echo a >"$SB_DIR/server-a-1.tar.gz.gpg"; echo b >"$T/home/me/server-b x.tar.gz.gpg"; touch -d '1 hour ago' "$SB_DIR/server-a-1.tar.gz.gpg"
    ANSWERS=$'file\n'"$T/home/me/server-b x.tar.gz.gpg"; _sb_pick_file "$T"
    assert_eq "$T/home/me/server-b x.tar.gz.gpg" "$SB_PICKED" "picked, a space in the name is fine"
    assert_eq "$T/home/me/server-b x.tar.gz.gpg" "$(_menu 2 | cut -d'|' -f1)" "newest first"; assert_contains "$(_menu 2)" "server-a-1" "both"
}
# --- alerts ---
test_every_limit_accepts_its_list() {
    alerts_defaults; alerts_save() { :; }; local k v
    for k in DISK_PCT RAM_FREE_PCT LOAD_PER_CORE SWAP_PCT SSHFAIL_COUNT REPEAT_HOURS FORECAST_DAYS; do
        : >"$T/menu"; printf '%s\n\n\n' "$k" >"$T/answers"; alerts_limits
        for v in $(_menu 2 | tr '|' '\n' | grep -xE '[0-9.]+' | grep -vxF ...); do
            printf '%s\n%s\n\n' "$k" "$v" >"$T/answers"; alerts_limits; assert_eq "$v" "${!k}" "$k"
        done
    done
    assert_eq "" "$(grep MSG "$T/ui.log")" "none refused"
}
test_daily_report() {
    alerts_defaults; alerts_save() { :; }; AL_STATE=$T/al; ANSWERS=07:00; alerts_daily; assert_eq 07:00 "$DAILY_REPORT" "set"
    rm "$T/answers"; ANSWERS=off; alerts_daily; assert_eq "" "$DAILY_REPORT" "off is stored as before"
}
# --- security ---
test_firewall_port_from_the_list() {
    ufw_active() { return 0; }; ssh_ports() { echo 22; }; admin_ip() { echo 198.51.100.9; }
    listening_ports() { printf 'tcp 443 public nginx\ntcp 3000 public node\ntcp 5432 local postgres\n'; }
    ANSWERS=$'3000/tcp\neverywhere'; firewall_port allow; assert_eq "ufw allow 3000/tcp" "$(cat "$T/run")" "everywhere"
    assert_contains "$(_menu 1)" "|3000/tcp|In use now - port 3000/tcp, node|" "port in use"
    assert_not_contains "$(_menu 1)" 5432 "not a local one"; assert_eq 1 "$(_menu 1 | grep -oF '|443/tcp|' | wc -l | xargs)" "web once"
    rm "$T/answers"; : >"$T/run"; ANSWERS=$'3000/tcp\n198.51.100.9'; firewall_port allow
    assert_eq "ufw allow from 198.51.100.9 to any port 3000 proto tcp" "$(cat "$T/run")" "one address"
}
test_block_ip_from_the_list() {
    ufw_active() { return 0; }; admin_ip() { echo 198.51.100.9; }; blocked_ips() { echo 203.0.113.1; }; ss() { :; }
    ssh_fail_ips() { printf '50 203.0.113.1\n40 203.0.113.2\n1 198.51.100.9\n'; }
    ANSWERS=203.0.113.2; block_ip; assert_contains "$(cat "$T/run")" "deny from 203.0.113.2" "blocked"
    assert_eq "203.0.113.2|40 failed SSH logins in 24 h|...|Type it myself|@" "$(_menu 1)" "not mine, not a blocked one"
}
test_fail2ban_forever() {
    F2B_JAIL=$T/jail; ssh_ports() { echo 22; }; admin_ip() { echo 1.2.3.4; }; systemctl() { :; }; fail2ban-client() { :; }
    ANSWERS=$'5\n10m\nforever'; f2b_settings; assert_contains "$(cat "$F2B_JAIL")" "bantime  = -1" "written as -1"
    rm "$T/answers"; ANSWERS=$'3\n1h\n1d'; f2b_settings; assert_contains "$(cat "$T/menu")" "@forever" "shown as forever"
}
# --- users ---
test_account_expiry_and_password_age() {
    ANSWERS=$(date -d '+30 days' +%F); user_expire bob; assert_eq "chage -E $ANSWERS bob" "$(cat "$T/run")" "date"
    rm "$T/answers"; : >"$T/run"; ANSWERS=never; user_expire bob; assert_eq "chage -E -1 bob" "$(cat "$T/run")" "never"
}
test_password_age_never() {
    guard() { return 0; }; pick_user() { echo bob; }; user_exists() { return 0; }; ANSWERS=$'age\nnever\n'; user_edit_menu bob; assert_contains "$(cat "$T/run")" "chage -M -1 bob" "never"
}
test_chown_and_chmod() {
    local f=$T/file; echo x >"$f"; pick_user() { echo root; }
    ANSWERS="$f"$'\nwww-data'; perm_chown; assert_eq "chown root:www-data $f" "$(cat "$T/run")" "group"
    assert_eq "root" "$(_menu 1 | cut -d'|' -f1)" "primary group first"
    rm "$T/answers"; : >"$T/run"; ANSWERS="$f"$'\n600'; perm_chmod; assert_eq "chmod 600 $f" "$(cat "$T/run")" "mode"
}
# --- RAM, disk, language, website ---
test_limit_sizes() {
    ram_kb() { echo 4000000; }; _limit_items $(( 200 * 1048576 ))
    assert_eq "256M 512M 1G 2G" "$(printf '%s\n' "${ITEMS[@]}" | grep -xE '[0-9]+[MG]' | xargs)" "above its use, within the RAM"
    assert_eq "tight - close to what it uses now" "${ITEMS[1]}" "warned"; assert_eq "2 x what it uses now" "${ITEMS[3]}" "compared"
}
test_limit_set_unknown_use() {
    ram_kb() { echo 4000000; }; _pick_service_mem() { echo shop; }; systemctl() { echo '[not set]'; }; cgroup_v2() { return 0; }; _mem_key() { echo MemoryMax; }
    ANSWERS=512M; limit_set; assert_contains "$(cat "$T/run")" "set-property shop MemoryMax=512M" "set"
}
test_biggest_files() {
    mkdir "$T/d"; truncate -s 12M "$T/d/big"; dd if=/dev/zero of="$T/d/big" bs=1M count=12 2>/dev/null
    ANSWERS=$'...\n'"$T/d"$'\n10\n'; big_files; assert_contains "$(tail -1 "$T/menu")" "$T/d/big|" "found"
    assert_not_contains "$(tail -1 "$T/menu")" "whole disk" "the folder list is not in the files"
}
test_locale_list() {
    locale() { printf 'C\nC.utf8\nPOSIX\nde_DE.utf8\nfr_FR\n'; }; assert_contains "$(_locale_list)" "de_DE.UTF-8" "listed"
    assert_not_contains "$(_locale_list)" POSIX "no others"
}
test_website_accounts() {
    tailscale() { echo '{"User":{"1":{"LoginName":"b@example.com"},"2":{"LoginName":"a@example.com"},"3":{"LoginName":"tagged-devices"}}}'; }
    ANSWERS=b@example.com; assert_eq b@example.com "$(wb_ask_owner T a@example.com)" "chosen"
    assert_eq "a@example.com||b@example.com||...|Type it myself|@a@example.com" "$(_menu 1)" "people only"
}

# a command that goes on writing after the line that is looked for, as the real ones do
_long() { printf '%s\n' "$@"; sleep 0.1; seq 30000; }
test_checks_read_long_output_to_the_end() {
    set -o pipefail                        # as server-manager.sh does
    pkg_mgr() { echo apt; }; dpkg() { :; }; ufw_installed() { return 0; }
    apt-config() { _long 'APT::Periodic::Unattended-Upgrade "1";'; }; assert_true "updates on" autoupd_enabled
    ufw() { _long 'Status: active'; }; assert_true "firewall on" ufw_active
    systemctl() { [[ $1 != list-unit-files ]] || _long 'chrony.service enabled'; }; run_visible() { echo install >>"$T/calls"; }
    opt_mark() { :; }; timedatectl() { :; }; ui_msg() { :; }
    opt_fix_time >/dev/null 2>&1; assert_false "time sync is there: not installed again" test -e "$T/calls"
}
test_autoupd_values() {
    pkg_mgr() { echo apt; }; dpkg() { :; }; local U='APT::Periodic::Unattended-Upgrade'
    apt-config() { printf '%s\n' "$OUT"; }
    OUT="$U \"7\";" assert_true "every 7 days" autoupd_enabled
    OUT="$U \"0\";" assert_false "0" autoupd_enabled
    OUT='APT::Periodic "";' assert_false "not set" autoupd_enabled
    OUT="$U \"1\";"$'\nAPT::Periodic::Enable "0";' assert_false "all of apt's timers are off" autoupd_enabled
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
