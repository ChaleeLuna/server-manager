#!/usr/bin/env bash
# End-to-end check of a deploy-only user with a REAL sshd. Not part of tests/run.sh.
#   docker run --rm -v "$PWD:/src:ro" server-manager-test bash /src/tests/e2e_deployuser.sh
# shellcheck disable=SC1090,SC1091,SC2034
apt-get update -qq >/dev/null && apt-get install -y -qq openssh-server openssh-client sshpass >/dev/null 2>&1
cp -a /etc/ssh /tmp/ssh.orig
source /src/tests/users_test.sh; setup_env
unset -f ssh-keygen; source /src/lib/shared/sshd.sh
rm -rf /etc/ssh; cp -a /tmp/ssh.orig /etc/ssh; mkdir -p /run/sshd
command ssh-keygen -q -t ed25519 -N '' -f /tmp/k; KEY=$(cat /tmp/k.pub)
_add shop; useradd -m -s /bin/bash normal; echo normal:pw12345678 | chpasswd
/usr/sbin/sshd -p 2222 || exit 1
fails=0
check() { if [[ $3 == *"$2"* ]]; then echo "ok   $1"; else echo "FAIL $1: [$3]"; fails=$((fails + 1)); fi; }
O=(-p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5)
S() { timeout 15 ssh "${O[@]}" -i /tmp/k -o BatchMode=yes "$@" 2>&1; echo "rc=$?"; }
check "deploys the ticked app"      "ROOT=0 --deploy shop" "$(S dep@127.0.0.1 shop)"
check "another app is refused"      "password is required" "$(S dep@127.0.0.1 api)"
check "no command"                  "can only deploy" "$(S dep@127.0.0.1 id)$(S dep@127.0.0.1 'bash -i')"
check "no terminal"                 "PTY allocation request failed" "$(S -tt dep@127.0.0.1 </dev/null)"
check "no file copy"                "rc=255" "$(timeout 15 sftp -P 2222 "${O[@]:2}" -i /tmp/k dep@127.0.0.1 </dev/null >/dev/null 2>&1; echo "rc=$?")"
check "no port forwarding"          "stdio forwarding failed" "$(S -W 127.0.0.1:2222 dep@127.0.0.1 </dev/null)"
check "no password"                 "Permission denied (publickey)" "$(timeout 15 sshpass -p x ssh "${O[@]}" -o PubkeyAuthentication=no dep@127.0.0.1 shop 2>&1)"
check "other users are not touched" "uid=" "$(timeout 15 sshpass -p pw12345678 ssh "${O[@]}" normal@127.0.0.1 id 2>&1)"
check "(a normal user can forward)" "SSH-2.0" "$(timeout 5 sshpass -p pw12345678 ssh "${O[@]}" -W 127.0.0.1:2222 normal@127.0.0.1 2>&1 </dev/null)"
gpasswd -d dep sm-deploy >/dev/null
check "group lost: still no shell"  "can only deploy" "$(S dep@127.0.0.1 id)"
exit $(( fails > 0 ))
