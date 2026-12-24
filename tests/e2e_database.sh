#!/usr/bin/env bash
# End-to-end test of the Database module against a REAL PostgreSQL container.
# Not part of tests/run.sh. Needs Docker. Run from the repo root:
#   E2E=$PWD/.superpowers/e2e-db; mkdir -p "$E2E"
#   docker run --rm -v /var/run/docker.sock:/var/run/docker.sock -v "$PWD:/src:ro" \
#     -v "$E2E:$E2E" -e E2E="$E2E" server-manager-test bash /src/tests/e2e_database.sh
# E2E is mounted at the same path so the Docker daemon finds the data folder.
# shellcheck disable=SC1090,SC1091
set -u
command -v docker >/dev/null || { apt-get update -qq && apt-get install -y -qq docker-cli docker-compose >/dev/null; } 2>&1 | tail -2
command -v ss >/dev/null || apt-get install -y -qq iproute2 >/dev/null 2>&1

source /src/lib/core.sh
CONF_DIR=$E2E/etc STATE_DIR=$E2E/state LOG_FILE=$E2E/sm.log
mkdir -p "$CONF_DIR" "$STATE_DIR"
register_module() { :; }; source_module_files() { :; }
for f in /src/lib/shared/*.sh /src/lib/modules/12-alerts/*.sh /src/lib/modules/20-users/users.sh /src/lib/modules/45-database/*.sh; do source "$f"; done
DB_DIR=$CONF_DIR/postgres DB_COMPOSE=$DB_DIR/compose.yml DB_ENV=$DB_DIR/postgres.env
DB_CONF=$DB_DIR/settings.conf DB_CREDS=$DB_DIR/credentials
DB_DATA=$E2E/data DB_BACKUP_DIR=$E2E/backups DB_RCLONE_CONF=$CONF_DIR/rclone.conf
ui_msg() { printf '  [msg] %s: %s\n' "$1" "${2%%$'\n'*}"; }; ui_info() { :; }; ui_yesno() { return 0; }; ui_text() { cat >/dev/null; }
clear() { :; }; tg_load() { return 1; }
db_free_port() { echo 55432; }           # the host's 5432 may be taken; ss here sees only this container

fails=0
check() { if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
cleanup() {
    db_compose down >/dev/null 2>&1
    docker network rm "$DB_NET" >/dev/null 2>&1
    docker run --rm -v "$E2E:/e" alpine sh -c 'rm -rf /e/data /e/backups /e/etc /e/state /e/sm.log' >/dev/null 2>&1
}
trap cleanup EXIT

check "install"            db_install
check "healthy"            test "$(db_state)" = healthy
p=$(db_create_user shop shop)
check "user + db created"  test ${#p} -eq 24
docker exec -i "$DB_CT" psql -v ON_ERROR_STOP=1 -U shop -d shop -q <<<"CREATE TABLE items (name text); INSERT INTO items VALUES ('apple');"
check "app connects over the network" \
    docker run --rm --network "$DB_NET" "$DB_IMAGE" psql "postgresql://shop:$p@$DB_CT:5432/shop" -qAtc "SELECT name FROM items"
db_load
check "backup"             db_backup_run
f=$(ls "$DB_BACKUP_DIR"/shop_*.dump | head -n1)
check "dump file"          test -s "$f"
check "roles file"         ls "$DB_BACKUP_DIR"/_roles_*.sql
docker exec -i "$DB_CT" psql -U shop -d shop -q <<<"DROP TABLE items;"
check "restore"            db_restore "$f" shop
check "row is back"        test "$(docker exec -i "$DB_CT" psql -U shop -d shop -qAt <<<"SELECT name FROM items")" = apple
check "backup taken before restore" test "$(ls "$DB_BACKUP_DIR"/shop_*.dump | wc -l)" -ge 2
check "restore into new name" db_restore "$f" shop_copy
check "copy has the row"   test "$(docker exec -i "$DB_CT" psql -U postgres -d shop_copy -qAt <<<"SELECT name FROM items")" = apple
check "delete user"        db_drop_user shop
echo "---- $fails failure(s)"
(( fails == 0 ))
