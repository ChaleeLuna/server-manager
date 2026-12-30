#!/usr/bin/env bash
# Tests for lib/modules/20-users/deployuser.sh - run with tests/run.sh (Docker). Real
# useradd, sudo and visudo; the UI is stubbed. SSH itself: tests/e2e_deployuser.sh
# shellcheck disable=SC1090,SC1091,SC2034
source /src/tests/assert.sh

setup_env() {
    T=$(mktemp -d)
    local u; for u in dep dep2 deploy; do userdel -rf "$u" 2>/dev/null; done
    rm -f /etc/sudoers.d/server-manager-*; rm -rf /root/server-manager-backup; groupdel sm-deploy 2>/dev/null
    rm -rf /usr/local/lib/server-manager /etc/ssh; mkdir -p /etc/ssh/sshd_config.d
    echo 'Include /etc/ssh/sshd_config.d/*.conf' >/etc/ssh/sshd_config
    source /src/lib/core.sh
    CONF_DIR=$T/etc STATE_DIR=$T/state LOG_FILE=$T/sm.log TMP_FILE=$T/tmp ADMIN=root TOOL_OLD_DIRS=$T/state/old-tool-dirs
    mkdir -p "$CONF_DIR" "$STATE_DIR"
    register_module() { :; }
    local f
    for f in /src/lib/shared/*.sh /src/lib/modules/20-users/*.sh /src/lib/modules/47-deploy/*.sh /src/lib/modules/30-security/audit.sh; do
        [[ $f == */module.sh ]] || source "$f"
    done
    DP_APPS_DIR=$CONF_DIR/apps SM_BASE_DIR=$T/tool
    for f in api shop; do mkdir -p "$DP_APPS_DIR/$f"; echo x >"$DP_APPS_DIR/$f/app.conf"; done
    mkdir -p "$SM_BASE_DIR"; printf '#!/bin/bash\necho "ROOT=$EUID $*"\n' >"$SM_BASE_DIR/server-manager.sh"
    chmod 755 "$T" "$SM_BASE_DIR" "$SM_BASE_DIR/server-manager.sh"
    _answer() { [[ -f $T/answers ]] || printf '%s\n' "${ANSWERS:-}" >"$T/answers"
        local a; a=$(head -n1 "$T/answers"); sed -i 1d "$T/answers"; printf '%s' "$a"; }
    ui_msg() { printf 'MSG %s\n%s\n' "$1" "$2" >>"$T/ui.log"; }
    ui_text() { cat >>"$T/ui.log"; }
    ui_input() { local a; a=$(_answer); [[ $a != "<cancel>" ]] || return 1; printf '%s' "$a"; }
    ui_yesno() { printf 'ASK %s\n' "$2" >>"$T/ui.log"; [[ $(_answer) == yes ]]; }
    ui_menu() { printf '%s\n' "$@" >>"$T/ui.log"; local a; a=$(_answer); [[ -n $a ]] || return 1; printf '%s' "$a"; }
    ui_checklist() { printf '%s\n' "$@" >>"$T/ui.log"; _answer | tr ' ' '\n'; }
    ssh_reload() { return 0; }
    KEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGJ0dXNlcmtleXRlc3QwMDAwMDAwMDAwMDAwMDAwMDAw me@pc"
    ssh-keygen() { echo "256 SHA256:x me@pc (ED25519)"; }
}
_as() { runuser -u "$@"; }
_add() { ANSWERS=$'deploy\ndep\n'"${1:-shop}"$'\nyes\n'"$KEY"; user_add; }

test_deploy_user_is_limited() {
    _add
    assert_eq "dep sm-deploy" "$(id -nG dep)" "groups"
    assert_eq '*' "$(pw_hash dep)" "no password fits"
    assert_eq "$DU_COMMAND" "$(getent passwd dep | cut -d: -f7)" "no shell"
    assert_eq 750 "$(stat -c %a /home/dep)" "home"
    assert_eq "DEPLOY" "$(user_flags dep)" "not shown as admin"
    assert_eq 1 "$(count_ssh_keys dep)" "key"
    assert_eq "root 755" "$(stat -c '%U %a' "$DU_COMMAND")" "script is root's"
    assert_contains "$(cat "$DU_SSH_FILE")" "Match Group sm-deploy" "sshd rule"
}
test_sudo_allows_only_the_ticked_app() {
    _add shop; local sm=$SM_BASE_DIR/server-manager.sh
    assert_eq "ROOT=0 --deploy shop" "$(_as dep -- sudo -n "$sm" --deploy shop 2>&1)" "shop"
    assert_false "api" _as dep -- sudo -n "$sm" --deploy api 2>/dev/null
    assert_false "more words" _as dep -- sudo -n "$sm" --deploy shop api 2>/dev/null
    assert_false "menu" _as dep -- sudo -n "$sm" 2>/dev/null
    assert_false "restore" _as dep -- sudo -n "$sm" --db-backup 2>/dev/null
    assert_false "root" _as dep -- sudo -n /bin/bash -c id 2>/dev/null
}
test_command_takes_only_an_app_name() {
    _add shop; local c
    for c in shop "deploy shop"; do
        assert_eq "ROOT=0 --deploy shop" "$(SSH_ORIGINAL_COMMAND=$c _as dep -- "$DU_COMMAND" 2>&1)" "$c"; done
    for c in "" bash "shop; id" 'shop $(id)' "../shop" $'shop\nid' "--deploy shop" "-c id" api; do
        assert_not_contains "$(SSH_ORIGINAL_COMMAND=$c _as dep -- "$DU_COMMAND" -c id 2>&1)" "uid=" "[$c] runs nothing"
        assert_false "[$c]" env SSH_ORIGINAL_COMMAND="$c" runuser -u dep -- "$DU_COMMAND" -c id 2>/dev/null; done
}
test_apps_can_be_changed() {
    _add shop; assert_eq shop "$(du_apps dep)" "before"
    rm "$T/answers"; ANSWERS="api shop" user_deploy_apps dep; assert_eq "api shop" "$(du_apps dep | paste -sd' ')" "after"
    rm "$T/answers"; ANSWERS="" user_deploy_apps dep; assert_eq "api shop" "$(du_apps dep | paste -sd' ')" "nothing ticked: kept"
}
test_rename_keeps_the_limits() {
    _add shop; rm "$T/answers"; ANSWERS=dep2 user_rename dep
    assert_eq "DEPLOY shop" "$(user_flags dep2) $(du_apps dep2)" "same rights"
}
test_no_app_or_cancel_makes_nothing() {
    ANSWERS=$'deploy\ndep\nshop\nno'; user_add; assert_false "cancelled" user_exists dep
    rm -rf "$DP_APPS_DIR" "$T/answers"; ANSWERS=$'deploy\ndep'; user_add
    assert_false "no app" user_exists dep; assert_contains "$(cat "$T/ui.log")" "no app yet" "why"
}
test_bad_sudo_rule_leaves_no_user() {
    sudo_write() { return 1; }; _add; assert_false "gone" user_exists dep
}
test_deploy_user_is_not_an_admin() {
    _add; assert_false "is_sudo" is_sudo dep
    assert_eq "" "$(root_admins)" "root is not turned off because of it"
    assert_eq "" "$(sec_nopasswd_users | grep -x dep)" "no security warning"
    sudo_write dep "$(du_rule shop api)"; assert_false "two apps" is_sudo dep
    sudo_write dep "$(du_rule shop), /bin/bash"; assert_true "deploy and more counts" is_sudo dep
    assert_eq dep "$(sec_nopasswd_users | grep -x dep)" "and is warned about"
    sudo_write dep "ALL=(ALL:ALL) ALL"; assert_true "real sudo still counts" is_sudo dep
    sudo_write dep "ALL=(root) /usr/bin/id"; assert_true "some commands still count" is_sudo dep
}
test_a_user_named_deploy_keeps_the_runner_rule() {
    echo 'gh-runner ALL=(root) NOPASSWD: /x/server-manager.sh --deploy *' >"$DP_SUDOERS"
    ANSWERS=$'deploy\ndeploy\nshop\nyes\n'"$KEY"; user_add
    assert_contains "$(cat "$DP_SUDOERS")" "gh-runner" "not overwritten"
    assert_eq "ROOT=0 --deploy shop" "$(runuser -u deploy -- sudo -n "$SM_BASE_DIR/server-manager.sh" --deploy shop 2>&1)" "its own rule works"
    rm "$T/answers"; pick_user() { echo deploy; }; ANSWERS=$'remove\nyes'; user_delete
    assert_false "deleted" user_exists deploy; assert_true "runner rule stays" test -f "$DP_SUDOERS"
}
test_a_lost_group_is_repaired() {
    _add; gpasswd -d dep sm-deploy >/dev/null; assert_true "still known" is_deploy_user dep
    rm "$T/answers"; ANSWERS=shop user_deploy_apps dep; assert_contains "$(id -nG dep)" sm-deploy "back"
}
_person() { useradd -m -s /bin/bash -G docker,adm dep; echo dep:pw12345678 | chpasswd; sudo_write dep "ALL=(ALL:ALL) NOPASSWD: ALL"; }
test_make_deploy_only() {
    groupadd -f docker; _person; echo mine >/home/dep/file; mkdir -p /home/dep/.ssh; echo "$KEY" >/home/dep/.ssh/authorized_keys
    crontab() { case $1 in -l) [[ ! -f $T/nocron ]] && echo '* * * * * /home/dep/x' ;; -r) touch "$T/nocron" ;; esac; }
    runuser -u dep -- sleep 300 & sleep 0.3
    ANSWERS=$'shop\nyes'; user_make_deploy dep
    assert_eq "dep sm-deploy" "$(id -nG dep)" "no other group"; assert_eq "* $DU_COMMAND" "$(pw_hash dep) $(getent passwd dep | cut -d: -f7)" "no password, no shell"
    assert_eq DEPLOY "$(user_flags dep)" "not an admin"; assert_false "root" runuser -u dep -- sudo -n /bin/bash -c id 2>/dev/null
    assert_eq "ROOT=0 --deploy shop" "$(SSH_ORIGINAL_COMMAND=shop runuser -u dep -- "$DU_COMMAND" 2>&1)" "deploys"
    assert_eq "" "$(pgrep -u dep)" "nothing runs any more"; assert_true "cron removed" test -f "$T/nocron"
    assert_contains "$(cat /root/server-manager-backup/crontab-dep-*)" "/home/dep/x" "cron saved"
    assert_eq "mine 1" "$(cat /home/dep/file) $(count_ssh_keys dep)" "files and keys kept"
    assert_contains "$(cat "$T/ui.log")" "docker" "said before"
}
test_make_deploy_only_refuses() {
    groupadd -f docker; _person; crontab() { return 1; }
    ADMIN=dep; ANSWERS=$'shop\nyes'; user_make_deploy dep; assert_eq 1 $? "the admin at work"; ADMIN=root
    rm -f "$T/answers"; ANSWERS=$'shop\nno'; user_make_deploy dep; assert_eq "SUDO /bin/bash" "$(user_flags dep) $(getent passwd dep | cut -d: -f7)" "said no: unchanged"
    usermod -g docker dep; user_make_deploy dep; assert_eq 1 $? "primary group docker"; usermod -g dep dep
    rm -f "$T/answers"; ANSWERS=$'shop\nyes'; sudo_write() { return 1; }; user_make_deploy dep; assert_false "failure leaves no sudo" is_sudo dep
}
test_audit_knows_the_expected_sudo_rules() {
    local f=/etc/sudoers.d/smtest-audit d="ALL=(root) NOPASSWD:"
    dp_sudoers_text >"$DP_SUDOERS"; echo 'root ALL=(ALL) NOPASSWD:ALL' >"$f"
    assert_eq "" "$(sec_nopasswd_users)" "the runner's own rule, and root"
    echo "/old/tool" >"$TOOL_OLD_DIRS"; dp_sudoers_text >"$DP_SUDOERS"
    assert_eq "" "$(sec_nopasswd_users)" "also for the folder the tool was moved from"
    echo "gh-runner $d /bin/bash" >"$f"; assert_eq gh-runner "$(sec_nopasswd_users)" "the runner with more rights"
    echo "gh-runner $d /tmp/x/server-manager.sh --deploy *" >"$f"; assert_eq gh-runner "$(sec_nopasswd_users)" "a script in another folder"
    echo "dep $d $SM_BASE_DIR/server-manager.sh --deploy *" >"$f"; assert_eq dep "$(sec_nopasswd_users)" "another user with the runner's rule"
    echo 'rooty ALL=(ALL) NOPASSWD: ALL' >"$f"; assert_eq rooty "$(sec_nopasswd_users)" "a name like root"
    rm "$f"
}
test_a_person_is_added_as_before() {
    ANSWERS=$'person\ndep\n\n\nno\nno'; user_add
    assert_eq "dep /bin/bash" "$(id -nG dep) $(getent passwd dep | cut -d: -f7)" "normal user"
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
