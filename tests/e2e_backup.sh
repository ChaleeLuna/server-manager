#!/usr/bin/env bash
# Real backup + restore inside a throw-away container - never on your own machine:
#   docker run --rm -v "$PWD:/src:ro" server-manager-test bash /src/tests/e2e_backup.sh
# Real: useradd, chpasswd, visudo, gpg, tar. Stubbed: systemctl, ufw, sshd, timedatectl.
# shellcheck disable=SC1090,SC1091
set -u
[[ -f /.dockerenv ]] || { echo "Run this only inside the test container (it creates and deletes users)." >&2; exit 1; }
FAILS=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; FAILS=$(( FAILS + 1 )); }
check() { local l=$1; shift; if "$@"; then ok "$l"; else bad "$l"; fi; }

source /src/lib/core.sh
mkdir -p "$CONF_DIR" "$STATE_DIR"; LOG_FILE=/tmp/sm.log
register_module() { :; }
source_module_files() { :; }
for f in /src/lib/shared/*.sh /src/lib/modules/*/*.sh; do [[ ${f##*/} == module.sh ]] || source "$f"; done
systemctl() { :; }; ufw() { :; }; sshd() { :; }; timedatectl() { [[ $1 == show ]] && echo UTC; return 0; }
tg_load() { return 1; }
ui_msg() { :; }; ui_info() { :; }

# --- a server with one admin -------------------------------------------------------
useradd -m -s /bin/bash -c "E2E" e2euser
echo 'e2euser:Secret-123' | chpasswd
hash=$(awk -F: '$1 == "e2euser" {print $2}' /etc/shadow)
mkdir -p /home/e2euser/.ssh; echo "ssh-ed25519 AAAAe2e e2e@pc" >/home/e2euser/.ssh/authorized_keys
echo "e2euser ALL=(ALL) ALL" >/etc/sudoers.d/server-manager-e2euser; chmod 440 /etc/sudoers.d/server-manager-e2euser
echo "A_DISK=90" >"$CONF_DIR/alerts.conf"
sb_key_new >/dev/null; key=$(cat "$SB_KEY"); sb_load

check "backup runs" sb_backup_run
file=$(sb_local_list | head -n1)
check "encrypted file made" test -s "$SB_DIR/$file"

# --- the server is lost ------------------------------------------------------------
userdel -r e2euser 2>/dev/null; rm -f /etc/sudoers.d/server-manager-e2euser; rm -rf "$CONF_DIR"
check "user gone" bash -c '! id e2euser >/dev/null 2>&1'

# --- restore -----------------------------------------------------------------------
d=$(mktemp -d); chmod 700 "$d"
check "opens with the key" sb_open "$SB_DIR/$file" "$key" "$d"
sb_restore_tool "$d" "$key" 0 >/tmp/tool.out
sb_restore_users "$d" >/tmp/users.out
check "user back" id e2euser
check "same password hash" test "$(awk -F: '$1 == "e2euser" {print $2}' /etc/shadow)" == "$hash"
check "key back" grep -qx "ssh-ed25519 AAAAe2e e2e@pc" /home/e2euser/.ssh/authorized_keys
check "key file owned by the user" test "$(stat -c %U /home/e2euser/.ssh/authorized_keys)" == e2euser
check "sudo back, 440" test "$(stat -c %a /etc/sudoers.d/server-manager-e2euser 2>/dev/null)" == 440
check "settings back" grep -qx "A_DISK=90" "$CONF_DIR/alerts.conf"
check "key kept for the next backup" test "$(cat "$SB_KEY")" == "$key"
w=$(mktemp -d); if sb_open "$SB_DIR/$file" WRONGKEY "$w"; then bad "wrong key refused"; else ok "wrong key refused"; fi; rm -rf "$w"
rm -rf "$d"
cat /tmp/tool.out /tmp/users.out
echo "---- $FAILS failure(s)"
(( FAILS == 0 ))
