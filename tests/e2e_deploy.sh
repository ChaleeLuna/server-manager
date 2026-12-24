#!/usr/bin/env bash
# End-to-end test of the Deploy module with REAL Docker (no GitHub, Cloudflare or
# Tailscale). Not part of tests/run.sh. Needs Docker. Run from the repo root:
#   E2E=$PWD/.superpowers/e2e-deploy; mkdir -p "$E2E"
#   docker run --rm --network host -v /var/run/docker.sock:/var/run/docker.sock \
#     -v "$PWD:/src:ro" -v "$E2E:$E2E" -e E2E="$E2E" server-manager-test bash /src/tests/e2e_deploy.sh
# --network host: the app's port 127.0.0.1:18080 on the Docker host is reachable here.
# shellcheck disable=SC1090,SC1091
set -u
command -v docker >/dev/null || { apt-get update -qq && apt-get install -y -qq docker-cli docker-compose >/dev/null; } 2>&1 | tail -2
command -v ss >/dev/null || apt-get install -y -qq iproute2 >/dev/null 2>&1

source /src/lib/core.sh
CONF_DIR=$E2E/etc STATE_DIR=$E2E/state LOG_FILE=$E2E/sm.log
mkdir -p "$CONF_DIR" "$STATE_DIR"
register_module() { :; }; source_module_files() { :; }
for f in /src/lib/shared/*.sh /src/lib/modules/12-alerts/*.sh /src/lib/modules/20-users/users.sh \
         /src/lib/modules/45-database/*.sh /src/lib/modules/47-deploy/*.sh; do source "$f"; done
DP_APPS_DIR=$CONF_DIR/apps DP_SRV=$E2E/srv DP_RUNNER_DIR=$E2E/runner DP_HISTORY=$STATE_DIR/deploy-history.log
DP_WAIT=60 DP_POLL=2
ui_msg() { printf '  [msg] %s: %s\n' "$1" "${2%%$'\n'*}"; }; ui_info() { :; }; ui_yesno() { return 0; }; ui_text() { cat >/dev/null; }
clear() { :; }; tg_load() { return 1; }

fails=0
check() { if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
page()  { curl -s -m 5 http://127.0.0.1:18080/; }
cleanup() {
    docker compose -p sm-demo down -v --rmi local >/dev/null 2>&1
    docker network rm "$DP_WEB_NET" >/dev/null 2>&1
    rm -rf "$E2E/etc" "$E2E/state" "$E2E/srv" "$E2E/runner" "$E2E/sm.log"
}
trap cleanup EXIT

# the app and its "runner checkout"
mkdir -p "$DP_APPS_DIR/demo"
printf 'APP_REPO=me/demo\nAPP_SERVICE=web\nAPP_PORT=80\nAPP_MODE=none\nAPP_LOCAL_PORT=18080\n' >"$DP_APPS_DIR/demo/app.conf"
ws=$DP_RUNNER_DIR/demo/_work/demo/demo; mkdir -p "$ws"
version() { # <text> <healthcheck command>
    echo "$1" >"$ws/index.html"
    printf 'FROM nginx:alpine\nCOPY index.html /usr/share/nginx/html/index.html\n' >"$ws/Dockerfile"
    cat >"$ws/docker-compose.prod.yml" <<EOT
services:
  web:
    build: .
    ports: ["8080:80"]
    healthcheck:
      test: ["CMD-SHELL", "$2"]
      interval: 2s
      timeout: 2s
      retries: 3
EOT
    git -C "$ws" add -A >/dev/null && git -C "$ws" -c user.email=t@t -c user.name=t commit -qm "$1" &&
        git -C "$ws" update-ref refs/remotes/origin/main HEAD
}
git -C "$ws" init -q -b main
good='wget -qO- http://127.0.0.1/ >/dev/null'

version v1 "$good"
check "deploy v1"                 dp_deploy demo
check "v1 answers"                test "$(page)" = v1
check "repo port 8080 was cleared" bash -c '! curl -s -m 3 http://127.0.0.1:8080/ | grep -q v1'
v1=$(dp_current)

version v2 "exit 1"
dp_deploy demo >/dev/null; rc=$?
check "broken v2 returns 1"       test $rc -eq 1
check "history says ROLLED-BACK"  grep -q $'\tROLLED-BACK\t' "$DP_HISTORY"
check "current is still v1"       test "$(dp_current)" = "$v1"
check "v1 answers after rollback" test "$(page)" = v1

version v3 "$good"
check "deploy v3"                 dp_deploy demo
check "v3 answers"                test "$(page)" = v3

check "menu rollback to v1"       dp_rollback demo "$v1"
check "v1 answers again"          test "$(page)" = v1

echo "---- $fails failure(s)"
(( fails == 0 ))
