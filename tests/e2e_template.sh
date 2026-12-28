#!/usr/bin/env bash
# End-to-end test of repository-template with REAL Docker: two apps made from it,
# deployed by the Deploy module, sharing one PostgreSQL. No GitHub, Cloudflare or
# Tailscale. Not part of tests/run.sh. Run from the repo root:
#   E2E=$PWD/.superpowers/e2e-template; mkdir -p "$E2E"
#   docker run --rm --network host -v /var/run/docker.sock:/var/run/docker.sock \
#     -v "$PWD:/src:ro" -v "$E2E:$E2E" -e E2E="$E2E" server-manager-test bash /src/tests/e2e_template.sh
#   -e TEMPLATE=repository-template-node tests the Node.js one
# shellcheck disable=SC1090,SC1091,SC2034
set -u; : "${E2E:?set it as shown above}"
command -v docker >/dev/null || { apt-get update -qq && apt-get install -y -qq docker-cli docker-compose docker-buildx >/dev/null; } 2>&1 | tail -2

source /src/lib/core.sh
CONF_DIR=$E2E/etc STATE_DIR=$E2E/state LOG_FILE=$E2E/sm.log
mkdir -p "$CONF_DIR" "$STATE_DIR"
register_module() { :; }; source_module_files() { :; }
for f in /src/lib/shared/*.sh /src/lib/modules/12-alerts/*.sh /src/lib/modules/20-users/users.sh \
         /src/lib/modules/45-database/*.sh /src/lib/modules/47-deploy/*.sh; do source "$f"; done
DP_APPS_DIR=$CONF_DIR/apps DP_SRV=$E2E/srv DP_RUNNER_DIR=$E2E/runner DP_HISTORY=$STATE_DIR/deploy-history.log
DP_WAIT=60 DP_POLL=1
DB_NET=e2e-template-db DB_CT=e2e-template-postgres DP_WEB_NET=e2e-template-web    # never the real ones
clear() { :; }; tg_load() { return 1; }

fails=0
check()  { if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
health() { curl -s -m 8 "http://127.0.0.1:$1/api/health"; }
code()   { curl -s -o /dev/null -m 8 -w '%{http_code}' "http://127.0.0.1:$1/api/health"; }
up()     { [[ $(health "$1") == '{"status":"ok","database":"ok"}' ]]; }
within() { local i; for i in $(seq 1 "$1"); do "${@:2}" && return 0; sleep 1; done; return 1; }
down_for_good() { local i; for i in $(seq 1 10); do [[ $(code "$1") == 200 ]] && return 1; sleep 0.7; done; return 0; }
cleanup() {
    local a
    for a in a b; do docker compose -p "sm-e2etpl-$a" down -v --rmi local; done >/dev/null 2>&1
    docker rm -f "$DB_CT" >/dev/null 2>&1; docker network rm "$DB_NET" "$DP_WEB_NET" >/dev/null 2>&1
    rm -rf "$E2E/etc" "$E2E/state" "$E2E/srv" "$E2E/runner" "$E2E/sm.log"
}
trap cleanup EXIT

docker network create "$DB_NET" >/dev/null
docker run -d --name "$DB_CT" --network "$DB_NET" -e POSTGRES_PASSWORD=e2epassword postgres:17-alpine >/dev/null
within 30 docker exec "$DB_CT" pg_isready -q -h 127.0.0.1 -U postgres

make_app() { # <a|b> <local port>
    local n=e2etpl-$1 ws
    docker exec "$DB_CT" createdb -U postgres "$1"
    mkdir -p "$DP_APPS_DIR/$n"
    printf 'APP_REPO=me/%s\nAPP_SERVICE=frontend\nAPP_PORT=8080\nAPP_HEALTH_PATH=/api/health\nAPP_MODE=public\nAPP_LOCAL_PORT=%s\nAPP_DB=%s\n' \
        "$n" "$2" "$1" >"$DP_APPS_DIR/$n/app.conf"
    printf 'DATABASE_URL=postgresql://postgres:e2epassword@%s:5432/%s\n' "$DB_CT" "$1" >"$DP_APPS_DIR/$n/.env"
    ws=$DP_RUNNER_DIR/$n/_work/$n/$n; mkdir -p "$ws"
    cp -R "/src/${TEMPLATE:-repository-template}/." "$ws"
    git -C "$ws" init -q && git -C "$ws" add -A &&
        git -C "$ws" -c user.email=t@t -c user.name=t commit -qm "$n" &&
        git -C "$ws" update-ref refs/remotes/origin/main HEAD
}
deploy() { dp_deploy "$1" >"$E2E/$1.log" 2>&1 || { tail -n 25 "$E2E/$1.log"; return 1; }; }

make_app a 18181; make_app b 18182
deploy e2etpl-a & pa=$!                 # at the same time, like two pushes
deploy e2etpl-b & pb=$!
check "deploy a"                      wait "$pa"
check "deploy b"                      wait "$pb"
check "a answers with its database"   up 18181
check "b answers with its database"   up 18182

A=$(docker ps -q --filter label=com.docker.compose.project=sm-e2etpl-a --filter label=com.docker.compose.service=backend)
docker stop -t 2 "$A" >/dev/null
check "a's site never uses b's backend" down_for_good 18181
check "b is not affected"             up 18182
docker rm "$A" >/dev/null
dp_app_load e2etpl-a
check "a starts a new backend"        dp_up "$(dp_rel_dir)/$(dp_current)"
check "a's nginx finds it"            within 30 up 18181

docker stop -t 2 "$DB_CT" >/dev/null
check "database down answers 503"     test "$(code 18181)" = 503

echo "---- $fails failure(s)"
rm -f "$E2E"/e2etpl-*.log
(( fails == 0 ))
