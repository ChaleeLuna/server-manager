#!/usr/bin/env bash
# End-to-end check of the Docker menu's readers against REAL Docker output. Not part of
# tests/run.sh. Read-only for everything except its own smtest-* containers (it never runs a
# cleanup). Run from the repo root:
#   docker run --rm --network host -v /var/run/docker.sock:/var/run/docker.sock \
#     -v "$PWD:/src:ro" server-manager-test bash /src/tests/e2e_docker.sh
# shellcheck disable=SC1090,SC1091
set -u
command -v docker >/dev/null || { apt-get update -qq && apt-get install -y -qq docker-cli docker-compose >/dev/null; } 2>&1 | tail -2

source /src/lib/core.sh
CONF_DIR=$(mktemp -d) STATE_DIR=$(mktemp -d) LOG_FILE=/dev/null
register_module() { :; }; source_module_files() { :; }
for f in /src/lib/shared/*.sh /src/lib/modules/45-database/*.sh /src/lib/modules/47-deploy/*.sh \
         /src/lib/modules/44-docker/*.sh; do [[ $f == */module.sh ]] || source "$f"; done
DP_APPS_DIR=$CONF_DIR/apps

fails=0
check() { if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
cleanup() { docker rm -f smtest-web smtest-stopped >/dev/null 2>&1; docker volume rm smtest-vol >/dev/null 2>&1; }
trap cleanup EXIT
cleanup

docker run -d --name smtest-web -p 0.0.0.0:18081:80 nginx:alpine >/dev/null
docker create --name smtest-stopped busybox true >/dev/null

check "docker is ready"            [ "$(docker_state)" = ready ]
ports=$(dk_open_ports)
check "open port of smtest-web"    grep -q $'^smtest-web\t0.0.0.0:18081 -> 80/tcp' <<<"$ports"
items=$(dk_container_items)
check "both listed"                bash -c 'grep -q "^smtest-web	running" <<<"$1" && grep -q "^smtest-stopped	created" <<<"$1"' _ "$items"
first_stopped=$(grep -vn $'\trunning' <<<"$items" | head -n1 | cut -d: -f1)
last_running=$(grep -n $'\trunning' <<<"$items" | tail -n1 | cut -d: -f1)
check "running first"              [ "${last_running:-0}" -lt "${first_stopped:-999}" ]
check "ram shown"                  grep -qE '^smtest-web	running · [0-9.]+% [0-9.]+[KMG]i?B' <<<"$items"
check "header has size"            grep -q ' used$' <<<"$(dk_header ready)"
check "df sizes are numbers"       bash -c '[[ $1 =~ ^[0-9]+$ ]] && (( $1 > 0 ))' _ "$(dk_used_bytes)"
check "stopped one is removable"   grep -qx smtest-stopped <<<"$(dk_removable_stopped)"
check "df text"                    grep -q "Build cache" <<<"$(dk_df_text)"
check "log state readable"         bash -c '[[ -n $1 ]]' _ "$(dk_log_state)"
lp=$(docker inspect -f '{{.LogPath}}' smtest-web)
if [[ -f $lp ]]; then check "log file of smtest-web" grep -q "^smtest-web|/" <<<"$(dk_log_files)"
else check "log files: path not visible here (Docker Desktop VM) - skipped safely" dk_log_files; fi
docker volume create smtest-vol >/dev/null
check "unused volume listed"       grep -q "^  smtest-vol  " <<<"$(dk_df_text)"
check "reclaim is a number"        bash -c '[[ $1 =~ ^[0-9]+$ ]]' _ "$(_dk_reclaim Images)"
check "dangling is a number"       bash -c '[[ $1 =~ ^[0-9]+$ ]]' _ "$(_dk_dangling_bytes)"
docker pause smtest-web >/dev/null
check "paused counted"             grep -q " 1 paused" <<<"$(dk_header ready)"
docker unpause smtest-web >/dev/null
echo "---- $fails failure(s)"
exit $(( fails > 0 ))
