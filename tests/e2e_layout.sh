#!/usr/bin/env bash
# Moves the data of a REAL PostgreSQL, once with success and once taken back. Not part of
# tests/run.sh. Run from the repo root:
#   E2E=$PWD/.superpowers/e2e-ly; mkdir -p "$E2E"
#   docker run --rm -v /var/run/docker.sock:/var/run/docker.sock -v "$PWD:/src:ro" \
#     -v "$E2E:$E2E" -e E2E="$E2E" server-manager-test bash /src/tests/e2e_layout.sh
# Its containers are named smtest-*; nothing else is touched.
# shellcheck disable=SC1090,SC1091,SC2034
set -u
command -v docker >/dev/null || { apt-get update -qq && apt-get install -y -qq docker-cli docker-compose >/dev/null; } 2>&1 | tail -2
source /src/tests/layout_test.sh; setup_env
CONF_DIR=$E2E/etc STATE_DIR=$E2E/state; mkdir -p "$CONF_DIR" "$STATE_DIR"
export COMPOSE_PROJECT_NAME=smtest-layout
DB_CT=smtest-pg DB_NET=smtest-net DB_DIR=$CONF_DIR/postgres DB_COMPOSE=$CONF_DIR/postgres/compose.yml DB_ENV=$CONF_DIR/postgres/postgres.env
DB_CONF=$DB_DIR/settings.conf DB_CREDS=$DB_DIR/credentials DB_BACKUP_DIR=$E2E/backups
DB_DATA_OLD=$E2E/old/data DB_DATA_NEW=$E2E/opt/postgresql/data DB_DATA=$DB_DATA_OLD
db_free_port() { echo 55433; }; tg_load() { return 1; }; ui_msg() { printf '  [msg] %s\n' "$2" | head -n2; }
fails=0; check() { if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
cleanup() { db_compose down >/dev/null 2>&1; docker network rm smtest-net >/dev/null 2>&1; rm -rf "${E2E:?}"/{etc,state,old,opt,backups}; }
trap cleanup EXIT
db_install || exit 1
db_sql <<<"CREATE DATABASE shop;"; db_sql shop <<<"CREATE TABLE t(v text); INSERT INTO t SELECT 'row'||g FROM generate_series(1,5000) g;"
rows() { db_sql shop <<<"SELECT count(*) FROM t;"; }
mount() { docker inspect -f '{{range .Mounts}}{{.Source}}{{end}}' smtest-pg; }

# 1. the new place does not work: everything goes back
eval "_real_$(declare -f db_wait_healthy)"
BREAK=1; db_wait_healthy() { [[ -n $BREAK ]] && grep -q "$DB_DATA_NEW" "$DB_COMPOSE" && return 1; _real_db_wait_healthy; }
layout_move_db; check "failure is reported" [ $? = 1 ]
BREAK=""
check "data is back"            [ -f "$DB_DATA_OLD/PG_VERSION" -a ! -L "$DB_DATA_OLD" ]
check "rows after going back"   [ "$(rows)" = 5000 ]
# 2. the real move
layout_move_db; check "moved" [ $? = 0 ]
check "rows after the move"     [ "$(rows)" = 5000 ]
check "container uses /opt"     [ "$(mount | sed 's|^/host_mnt||')" = "$DB_DATA_NEW" ]
check "link in the old place"   [ "$(readlink "$DB_DATA_OLD")" = "$DB_DATA_NEW" ]
db_sql shop <<<"INSERT INTO t VALUES ('new');"; db_restart
check "still there after a restart" [ "$(rows)" = 5001 ]
exit $(( fails > 0 ))
