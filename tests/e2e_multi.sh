#!/usr/bin/env bash
# End-to-end test of repository-template-multi with REAL Docker: one app with several frontends,
# deployed by the Deploy module. No GitHub or database; Cloudflare is not connected, Tailscale is
# a stub. Not part of tests/run.sh. Run from the repo root:
#   E2E=$PWD/.superpowers/e2e-multi; mkdir -p "$E2E"
#   docker run --rm --network host -v /var/run/docker.sock:/var/run/docker.sock \
#     -v "$PWD:/src:ro" -v "$E2E:$E2E" -e E2E="$E2E" server-manager-test bash /src/tests/e2e_multi.sh
# shellcheck disable=SC1090,SC1091,SC2034
: "${E2E:?set it as shown above}"
command -v docker >/dev/null || { apt-get update -qq && apt-get install -y -qq docker-cli docker-compose docker-buildx >/dev/null; } 2>&1 | tail -2

source /src/lib/core.sh
CONF_DIR=$E2E/etc STATE_DIR=$E2E/state LOG_FILE=$E2E/sm.log
mkdir -p "$CONF_DIR" "$STATE_DIR"
register_module() { :; }; source_module_files() { :; }
for f in /src/lib/shared/*.sh /src/lib/modules/12-alerts/*.sh /src/lib/modules/20-users/users.sh \
         /src/lib/modules/45-database/*.sh /src/lib/modules/47-deploy/*.sh; do source "$f"; done
DP_APPS_DIR=$CONF_DIR/apps DP_SRV=$E2E/srv DP_RUNNER_DIR=$E2E/runner DP_HISTORY=$STATE_DIR/deploy-history.log
DP_WAIT=60 DP_POLL=1
DP_WEB_NET=e2e-multi-web                             # never the real one
clear() { :; }; tg_load() { return 1; }

fails=0
check()  { if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
dp_ts_serve_on()  { echo "on $1" >>"$E2E/ts.log"; }
dp_ts_serve_off() { echo "off $1" >>"$E2E/ts.log"; }
tg() { cat "$E2E/tg.log" 2>/dev/null; }; db_notify() { echo "$1 $2" >>"$E2E/tg.log"; }

APP=e2emulti WEB=18191 ADMIN=18192 WS=$DP_RUNNER_DIR/e2emulti/_work/e2emulti/e2emulti
code() { curl -s -o /dev/null -m 8 -w '%{http_code}' "http://127.0.0.1:$1$2"; }   # <port> <path>
is()   { [[ $(code "$1" "$2") == "$3" ]]; }
site() { ( dp_app_load $APP; dp_site_line "$1" ); }
runs() { ( dp_app_load $APP; dp_current ); }
commit() { git -C "$WS" add -A && git -C "$WS" -c user.email=t@t -c user.name=t commit -qm "$1" && git -C "$WS" update-ref refs/remotes/origin/main HEAD; }
deploy() { dp_deploy $APP >"$E2E/deploy.out" 2>&1; }
change() { dp_site_change_mode $APP "$@" >"$E2E/deploy.out" 2>&1; }
show()   { "$@" || { tail -n 25 "$E2E/deploy.out"; return 1; }; }
cleanup() {
    docker compose -p sm-$APP down -v --rmi local >/dev/null 2>&1; docker network rm "$DP_WEB_NET" >/dev/null 2>&1
    rm -rf "$E2E"/{etc,state,srv,runner,sm.log,ts.log,tg.log,deploy.out}
}
trap cleanup EXIT

mkdir -p "$DP_APPS_DIR/$APP" "$WS"
printf 'APP_REPO=me/%s\nAPP_SERVICE=web\nAPP_PORT=8080\nAPP_HEALTH_PATH=/api/health\nAPP_MODE=public\nAPP_LOCAL_PORT=%s\nAPP_SITE=admin|8080|private||8443|%s|/api/health\n' \
    $APP $WEB $ADMIN >"$DP_APPS_DIR/$APP/app.conf"
cp -R /src/repository-template-multi/. "$WS"; git -C "$WS" init -q; commit first

check "first deploy"                          show deploy
check "web answers"                           is $WEB /api/health 200
check "admin answers"                         is $ADMIN /api/health 200
check "public web: internal is closed"        is $WEB /api/internal/hello 404
check "private admin: internal answers"       is $ADMIN /api/internal/hello 200
check "admin is in the tailnet"               grep -qx "on 8443" "$E2E/ts.log"

check "admin becomes public"                  show change admin public "" ""
check "its internal routes are closed"        is $ADMIN /api/internal/hello 404
check "it left the tailnet"                   grep -qx "off 8443" "$E2E/ts.log"
check "web did not notice"                    is $WEB /api/health 200
check "admin becomes private again"           show change admin private "" 8443
check "its internal routes are open"          is $ADMIN /api/internal/hello 200

# a third site, made as AGENTS.md says
cp -R "$WS/frontends/web" "$WS/frontends/docs"
awk '/^  web:/ {p = 1} /^  admin:/ {p = 0} p' "$WS/docker-compose.prod.yml" | sed 's/^  web:/  docs:/; s#frontends/web#frontends/docs#' >"$E2E/docs.yml"
awk -v f="$E2E/docs.yml" '/^  admin:/ {while ((getline l < f) > 0) print l} {print}' "$WS/docker-compose.prod.yml" >"$E2E/prod.yml" && cat "$E2E/prod.yml" >"$WS/docker-compose.prod.yml"; rm -f "$E2E"/{docs,prod}.yml
commit docs
check "deploy with a third site"              show deploy
DOCS=$(site docs | cut -d'|' -f6)
check "docs has mode none"                    test "$(site docs | cut -d'|' -f3)" = none
check "docs runs on this server only"         is "${DOCS:-1}" / 200
check "docs: internal is closed"              is "${DOCS:-1}" /api/internal/hello 404
check "Telegram names it"                     grep -q "new frontend docs" "$E2E/tg.log"

good=$(runs)
echo "broken {" >>"$WS/frontends/admin/nginx/default.conf.template"; commit broken
check "a broken admin fails the deploy"       eval '! deploy'
check "the version before runs"               test "$(runs)" = "$good"
check "web is back"                           is $WEB /api/health 200
check "admin is back, still private"          is $ADMIN /api/internal/hello 200

git -C "$WS" checkout -q HEAD~1 -- frontends/admin
rm -r "$WS/frontends/docs"; awk '/^  docs:/ {s = 1} /^  admin:/ {s = 0} !s' "$WS/docker-compose.prod.yml" >"$E2E/prod.yml" && cat "$E2E/prod.yml" >"$WS/docker-compose.prod.yml"; rm -f "$E2E/prod.yml"
commit "without docs"
check "deploy without docs"                   show deploy
check "docs is forgotten"                     eval '! site docs >/dev/null'
check "docs has no container"                 test -z "$(docker ps -aq --filter label=com.docker.compose.project=sm-$APP --filter label=com.docker.compose.service=docs)"

echo "---- $fails failure(s)"
(( fails == 0 ))
