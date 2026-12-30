# shellcheck shell=bash
# =============================================================================
#  45-database/config.sh - paths, settings, names, the compose file, free port
# =============================================================================

DB_DIR="$CONF_DIR/postgres"                       # compose project folder
DB_COMPOSE="$DB_DIR/compose.yml"
DB_ENV="$DB_DIR/postgres.env"                     # POSTGRES_PASSWORD=... (600)
DB_CONF="$DB_DIR/settings.conf"
DB_CREDS="$DB_DIR/credentials"                    # "user database password" (600)
DB_DATA_NEW=/opt/postgresql/data DB_DATA_OLD=/var/lib/server-manager/postgres/data
DB_DATA=$(in_opt "$DB_DATA_NEW" "$DB_DATA_OLD")
DB_BACKUP_DIR=/var/backups/server-manager/postgres
DB_RCLONE_CONF="$CONF_DIR/rclone.conf"
DB_CT=server-manager-postgres                     # container name = host name for apps
DB_NET=server-manager-db                          # shared Docker network for apps

DB_KEYS=(DB_IMAGE DB_PORT DB_SCHEDULE DB_KEEP_LOCAL DB_KEEP_DRIVE DB_DRIVE_DIR)

db_defaults() {
    DB_IMAGE=postgres:17 DB_PORT=5432 DB_SCHEDULE=off DB_KEEP_LOCAL=7 DB_KEEP_DRIVE=30
    DB_DRIVE_DIR="server-manager/$(hostname)/postgres"
}

db_load() {
    db_defaults
    [[ -f $DB_CONF ]] || return 0
    local k v
    while IFS='=' read -r k v; do
        case $k in
            DB_IMAGE)      [[ $v =~ ^postgres:[A-Za-z0-9._-]+$ ]] && DB_IMAGE=$v ;;
            DB_PORT)       [[ $v =~ ^[0-9]{4,5}$ ]] && (( v >= 1024 && v <= 65535 )) && DB_PORT=$v ;;
            DB_SCHEDULE)   [[ $v == off || $v =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] && DB_SCHEDULE=$v ;;
            DB_KEEP_LOCAL|DB_KEEP_DRIVE)
                           [[ $v =~ ^[0-9]{1,3}$ ]] && (( v >= 1 )) && printf -v "$k" '%s' "$v" ;;
            DB_DRIVE_DIR)  [[ $v =~ ^[A-Za-z0-9._/-]+$ ]] && DB_DRIVE_DIR=$v ;;
        esac
    done <"$DB_CONF"
}

db_save() {
    local k
    mkdir -p "$DB_DIR"
    { echo "# server-manager database settings - edit from the menu: Database"
      for k in "${DB_KEYS[@]}"; do printf '%s=%s\n' "$k" "${!k}"; done; } >"$DB_CONF"
    chmod 600 "$DB_CONF"
}

# db_valid_name <name>  - a database / user name the tool accepts
db_valid_name() {
    [[ $1 =~ ^[a-z_][a-z0-9_]{0,62}$ ]] || return 1
    case $1 in postgres|template0|template1) return 1 ;; esac
    # SQL reserved words: CREATE DATABASE user / order ... would fail
    case " all analyse analyze and any array as asc asymmetric authorization both case cast check collate column concurrently constraint create cross current_catalog current_date current_role current_schema current_time current_timestamp current_user default deferrable desc distinct do else end except false fetch for foreign freeze from full grant group having ilike in initially inner intersect into is isnull join lateral leading left like limit localtime localtimestamp natural not notnull null offset on only or order outer overlaps placing primary public references returning right select session_user similar some symmetric system_user table tablesample then to trailing true union unique user using variadic verbose when where window with " in
        *" $1 "*) return 1 ;;
    esac
}

db_installed() { [[ -f $DB_COMPOSE ]]; }

# db_free_port  - 5432 when free, else the first free port from 5433
db_free_port() {
    local p=5432
    while [[ -n $(ss -ltnH "sport = :$p" 2>/dev/null) ]]; do (( p++ )); (( p > 5499 )) && break; done
    echo "$p"
}

# db_compose_text  - the compose.yml for the current settings
db_compose_text() {
    cat <<EOF
# Created by server-manager (Database). Change it from the menu: Database.
services:
  postgres:
    image: $DB_IMAGE
    container_name: $DB_CT
    restart: unless-stopped
    env_file: postgres.env
    ports:
      - "127.0.0.1:$DB_PORT:5432"
    volumes:
      - "$DB_DATA:/var/lib/postgresql/data"
    networks:
      - $DB_NET
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -h 127.0.0.1 -U postgres"]
      interval: 10s
      timeout: 5s
      retries: 5

networks:
  $DB_NET:
    external: true
EOF
}

# db_without_test_copies  - the database names on stdin, minus the copies the weekly
# restore test made itself (listed in restore-test-made): those are never backed up
db_without_test_copies() {
    local f="$STATE_DIR/restore-test-made"
    if [[ -s $f ]]; then grep -vxF -f "$f" || true; else cat; fi
}
