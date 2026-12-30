#!/usr/bin/env bash
# Tests for install.sh and lib/modules/90-update/layout.sh - run with tests/run.sh (Docker).
# Real files, links and sudo; docker and the UI are stubbed. Real PostgreSQL: tests/e2e_layout.sh
# shellcheck disable=SC1090,SC1091,SC2034,SC2030,SC2031
source /src/tests/assert.sh

setup_env() {
    T=$(mktemp -d); chmod 755 "$T"
    source /src/lib/core.sh
    CONF_DIR=$T/etc STATE_DIR=$T/state LOG_FILE=$T/sm.log TMP_FILE=$T/tmp ADMIN=root VERSION=1.0.0
    TOOL_OLD_DIRS=$STATE_DIR/old-tool-dirs; mkdir -p "$CONF_DIR" "$STATE_DIR"
    register_module() { :; }; source_module_files() { :; }
    local f
    for f in /src/lib/shared/*.sh /src/lib/modules/{12-alerts,20-users,45-database,47-deploy,48-backup,87-website,90-update}/*.sh; do
        [[ $f == */module.sh || $f == */menu.sh ]] || source "$f"
    done
    DP_APPS_DIR=$CONF_DIR/apps DP_SRV_OLD=$T/srv/apps DP_SRV_NEW=$T/opt/apps DP_SRV=$T/srv/apps DP_SUDOERS=$T/sudoers
    DB_DIR=$CONF_DIR/postgres DB_COMPOSE=$CONF_DIR/postgres/compose.yml DB_CONF=$CONF_DIR/postgres/settings.conf
    DB_DATA_OLD=$T/var/data DB_DATA_NEW=$T/opt/postgresql/data DB_DATA=$T/var/data
    SB_CONF=$CONF_DIR/backup.conf
    LY_TOOL=$T/opt/server-manager LY_BIN=$T/bin/server-manager BASE_DIR=$T/home/tool-1.0; SM_BASE_DIR=$BASE_DIR
    ui_msg() { printf 'MSG %s\n%s\n' "$1" "$2" >>"$T/ui.log"; }; ui_info() { :; }; ui_text() { cat >>"$T/ui.log"; }
    ui_yesno() { return "${ANSWER:-0}"; }
    selfupdate_restart() { echo restarted >>"$T/ui.log"; }
    alerts_enabled() { return 1; }; wb_enabled() { return 1; }; has_systemd() { return 1; }; db_notify() { :; }
    touch "$T/ui.log"
}
_apps() { mkdir -p "$DP_APPS_DIR/shop" "$DP_SRV/shop/releases/r1"; echo x >"$DP_APPS_DIR/shop/app.conf"; ln -s "$DP_SRV/shop/releases/r1" "$DP_SRV/shop/current"; echo hi >"$DP_SRV/shop/releases/r1/f"; }
_tool() {
    mkdir -p "$BASE_DIR"; cp -a /src/lib /src/install.sh "$BASE_DIR/"
    printf '#!/bin/bash\necho "ROOT=$EUID $*"\n' >"$BASE_DIR/server-manager.sh"; chmod 777 "$BASE_DIR/server-manager.sh"
    chown -R nobody "$BASE_DIR"; mkdir -p "$BASE_DIR.prev/lib"; echo 'VERSION="0.9.0"' >"$BASE_DIR.prev/lib/core.sh"
}

test_in_opt_picks_the_folder() {
    local o=$T/o n=$T/n
    assert_eq "$n" "$(in_opt "$n" "$o")" "new server"
    mkdir "$o"; assert_eq "$n" "$(in_opt "$n" "$o")" "old one is empty"
    echo x >"$o/f"; assert_eq "$o" "$(in_opt "$n" "$o")" "old one is used"
    mv "$o" "$n"; ln -s "$n" "$o"; assert_eq "$n" "$(in_opt "$n" "$o")" "moved"
}
test_apps_move() {
    _apps; layout_move_apps; assert_eq 0 $? "ok"
    assert_eq "$T/opt/apps" "$(readlink "$T/srv/apps")" "link left"
    assert_eq hi "$(cat "$T/opt/apps/shop/current/f")" "current works"
    assert_eq "$T/opt/apps/shop/releases/r1" "$(readlink "$T/opt/apps/shop/current")" "current names the new place"
    assert_eq "$T/opt/apps" "$DP_SRV" "used from now on"
}
test_apps_move_refuses() {
    _apps; mkdir -p "$T/opt/apps"; echo mine >"$T/opt/apps/x"
    layout_move_apps; assert_eq 1 $? "target in use"
    assert_true "nothing moved" test -d "$T/srv/apps/shop" -a ! -L "$T/srv/apps"; assert_eq mine "$(cat "$T/opt/apps/x")" "kept"
    rm -r "$T/opt/apps"; ( flock 9; sleep 3 ) 9>"$STATE_DIR/deploy-shop.lock" & sleep 0.3
    layout_move_apps; assert_eq 1 $? "a deploy runs"; assert_true "not moved" test ! -L "$T/srv/apps"
}
test_apps_move_other_disk() {
    _apps; _ly_same_disk() { return 1; }; layout_move_apps; assert_eq 1 $? "refused"
    assert_contains "$(cat "$T/ui.log")" "different disks" "why"; assert_true "there" test -f "$T/srv/apps/shop/current/f"
}
# docker stub: DBS = the databases it shows; $T/stopped while stopped
_db() {
    mkdir -p "$DB_DIR" "$DB_DATA"; echo 17 >"$DB_DATA/PG_VERSION"; db_defaults; db_save; db_compose_text >"$DB_COMPOSE"
    db_need_docker() { return 0; }; db_backup_run() { echo backup >>"$T/calls"; return "${BACKUP_RC:-0}"; }
    db_compose() { echo "compose $1 $(grep -o '"[^"]*:/var/lib' "$DB_COMPOSE")" >>"$T/calls"; case $1 in stop) touch "$T/stopped" ;; up) rm -f "$T/stopped" ;; esac; }
    docker() { [[ -f $T/stopped ]] && echo false || echo true; }
    docker_unmark_stopped() { :; }; DB_WAIT=1
    db_state() { [[ -f $T/stopped ]] || { [[ -n ${BAD_NEW:-} ]] && grep -q "$DB_DATA_NEW" "$DB_COMPOSE" && echo starting || echo healthy; }; }
    db_sql() { cat >/dev/null; printf 'postgres\nshop\n'; }
}
test_db_move() {
    _db; layout_move_db; assert_eq 0 $? "ok"
    assert_eq 17 "$(cat "$T/opt/postgresql/data/PG_VERSION")" "moved"; assert_eq "$DB_DATA_NEW" "$(readlink "$DB_DATA_OLD")" "link"
    assert_eq "$DB_DATA_NEW" "$DB_DATA" "used from now on"; assert_contains "$(cat "$DB_COMPOSE")" "$DB_DATA_NEW:/var/lib" "compose"
    assert_eq backup "$(head -n1 "$T/calls")" "backup first"
}
test_db_move_is_taken_back() {
    _db; local before; before=$(cat "$DB_COMPOSE"); BAD_NEW=1
    layout_move_db; assert_eq 1 $? "fails"
    assert_true "real folder again" test -f "$DB_DATA_OLD/PG_VERSION" -a ! -L "$DB_DATA_OLD"; assert_false "nothing left" test -e "$DB_DATA_NEW"
    assert_eq "$before" "$(cat "$DB_COMPOSE")" "compose back"; assert_eq healthy "$(db_state)" "runs again"
    assert_contains "$(cat "$T/ui.log")" "did not start in the new place" "why"
}
test_db_move_needs_a_backup() {
    _db; BACKUP_RC=1; layout_move_db; assert_eq 1 $? "stops"
    assert_true "not moved" test ! -L "$DB_DATA_OLD"; assert_not_contains "$(cat "$T/calls")" "compose stop" "never stopped"
}
test_db_move_lost_database_is_noticed() {
    _db; db_sql() { cat >/dev/null; echo postgres; grep -q "$DB_DATA_NEW" "$DB_COMPOSE" || echo shop; }
    layout_move_db; assert_eq 1 $? "fails"; assert_true "taken back" test ! -L "$DB_DATA_OLD"
}
test_tool_move() {
    _tool; dp_sudoers_install; local old=$BASE_DIR
    layout_move_tool; assert_eq "$T/opt/server-manager" "$(readlink "$old")" "link"
    assert_eq "root 755" "$(stat -c '%U %a' "$LY_TOOL/server-manager.sh")" "only root can change it"
    assert_eq "" "$(find "$LY_TOOL" ! -user root)" "all of it is root's"
    assert_eq "$LY_TOOL/server-manager.sh" "$(readlink "$LY_BIN")" "command"
    assert_true "previous version came along" test -f "$LY_TOOL.prev/lib/core.sh"; assert_eq 0.9.0 "$(selfupdate_prev_version)" "and is found"
    assert_false "no copy left" test -e "$old.moved"; assert_contains "$(cat "$T/ui.log")" restarted "restarted"
    # the runner's rule: the new path, and the old one that workflows on GitHub still name
    useradd -r gh-runner 2>/dev/null; cp "$DP_SUDOERS" /etc/sudoers.d/smtest; chmod 440 /etc/sudoers.d/smtest
    assert_eq "ROOT=0 --deploy shop" "$(runuser -u gh-runner -- sudo -n "$LY_TOOL/server-manager.sh" --deploy shop 2>&1)" "new path"
    assert_eq "ROOT=0 --deploy shop" "$(runuser -u gh-runner -- sudo -n "$old/server-manager.sh" --deploy shop 2>&1)" "old path"
    rm /etc/sudoers.d/smtest
}
test_tool_move_refuses() {
    _tool; mkdir "$BASE_DIR/photos"; layout_move_tool; assert_eq 1 $? "other files"; rmdir "$BASE_DIR/photos"
    mkdir "$BASE_DIR/.git"; layout_move_tool; assert_eq 1 $? "git copy"; rmdir "$BASE_DIR/.git"
    mkdir -p "$LY_TOOL"; layout_move_tool; assert_eq 1 $? "target there"
    assert_true "still in place" test -f "$BASE_DIR/server-manager.sh" -a ! -L "$BASE_DIR"
}
test_tool_move_failure_changes_nothing() {
    _tool; ln() { return 1; }; layout_move_tool; assert_eq 1 $? "fails"
    assert_true "back" test -f "$BASE_DIR/server-manager.sh" -a ! -L "$BASE_DIR"; assert_false "nothing in opt" test -e "$LY_TOOL"
}
test_refresh_sets_the_timers_again() {
    BASE_DIR=/new; alerts_enabled() { return 0; }; alerts_load() { :; }; db_load() { DB_SCHEDULE=03:00; }; sb_load() { SB_SCHEDULE=04:00; }
    alerts_enable() { echo "alerts $BASE_DIR" >>"$T/calls"; }; db_schedule_set() { echo "db $1" >>"$T/calls"; }; sb_schedule_set() { return 1; }
    assert_eq "server backup timer" "$(layout_refresh)" "what failed"; assert_eq "alerts /new db 03:00" "$(paste -sd' ' "$T/calls")" "the others"
}

# ---- install.sh
_release() { # version in the code
    mkdir -p "$T/b/top"; cp -a /src/lib /src/server-manager.sh /src/install.sh "$T/b/top/"; sed -i "s/^VERSION=.*/VERSION=\"$1\"/" "$T/b/top/lib/core.sh"
    chown -R nobody "$T/b/top"; tar -C "$T/b" -czf "$T/r.tar.gz" top
    printf '{ "tag_name": "v2.0.0",\n "tarball_url": "file://%s" }' "$T/r.tar.gz" >"$T/api.json"
}
_install() { SM_ROOT=$T/root SERVER_MANAGER_RELEASE_API=file://$T/api.json bash /src/install.sh 2>&1; }
test_install() {
    _release 2.0.0; _install >"$T/out"; assert_eq 0 $? "ok"
    assert_eq "root 755" "$(stat -c '%U %a' "$T/root/opt/server-manager/server-manager.sh")" "in /opt, root's"
    assert_eq "$T/root/opt/server-manager/server-manager.sh" "$(readlink "$T/root/usr/local/bin/server-manager")" "command"
    assert_eq server-manager "$(ls -A "$T/root/opt")" "no rests"
    assert_contains "$(_install)" "already there" "not twice"
}
test_install_refuses_a_second_copy() {
    _release 2.0.0; mkdir -p "$T/root/etc/systemd/system" "$T/home/sm"; touch "$T/home/sm/server-manager.sh"
    echo "ExecStart=/bin/bash \"$T/home/sm/server-manager.sh\" --alerts-run" >"$T/root/etc/systemd/system/server-manager-alerts.service"
    assert_contains "$(_install)" "already installed in $T/home/sm" "says where"; assert_false "nothing" test -e "$T/root/opt/server-manager"
}
test_install_checks_the_download() {
    _release 1.9.0; assert_contains "$(_install)" "is not server-manager v2.0.0" "wrong version"
    assert_eq "" "$(ls -A "$T/root/opt")" "nothing left"
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
