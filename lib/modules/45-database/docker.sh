# shellcheck shell=bash
# =============================================================================
#  45-database/docker.sh - install / start / stop PostgreSQL with docker compose,
#                          run SQL, Telegram messages
# =============================================================================

# db_notify ok|fail <text>  - Telegram message like Alerts send; skipped when
# Telegram is not set up, never fails the caller
db_notify() {
    tg_load 2>/dev/null || return 0
    local e="✅"; [[ $1 == fail ]] && e="❌"
    alert_event "$e" "$2" 2>/dev/null || true
    return 0
}

db_compose() { docker compose --project-directory "$DB_DIR" -f "$DB_COMPOSE" "$@"; }

db_have_docker() { command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; }

_db_compose_missing() {
    ui_msg "Database" "Docker is installed, but its compose plugin is missing. Install it:
  apt install docker-compose-v2        (Ubuntu / Debian packages)
  apt install docker-compose-plugin    (Docker's own packages)
then come back here."
}

db_need_docker() {
    if ! command -v docker >/dev/null 2>&1; then
        ui_msg "Database" "Docker is not installed. Use: Database > Install PostgreSQL."; return 1
    fi
    docker compose version >/dev/null 2>&1 || { _db_compose_missing; return 1; }
    if ! docker info >/dev/null 2>&1; then
        ui_msg "Database" "Docker is installed but not running. Start it:
  systemctl start docker"; return 1
    fi
}

db_state() { docker inspect -f '{{.State.Health.Status}}' "$DB_CT" 2>/dev/null | head -n1; }

# db_need_running  - 0 when PostgreSQL is installed and healthy, else says what to do
db_need_running() {
    if ! db_installed; then
        ui_msg "Database" "PostgreSQL is not installed yet. Use: Database > Install PostgreSQL."
        return 1
    fi
    db_need_docker || return 1
    local s; s=$(db_state)
    [[ $s == healthy ]] && return 0
    ui_msg "Database" "PostgreSQL is not running (state: ${s:-stopped}).
Start it with: Database > Start."
    return 1
}

# db_sql [database]  - runs the SQL read from stdin as the superuser; quiet, unaligned
db_sql() { docker exec -i "$DB_CT" psql -v ON_ERROR_STOP=1 -U postgres -d "${1:-postgres}" -qAt; }

# db_wait_healthy  - waits up to DB_WAIT seconds
db_wait_healthy() {
    local i
    for (( i = 0; i < ${DB_WAIT:-60}; i++ )); do
        [[ $(db_state) == healthy ]] && return 0
        sleep 1
    done
    return 1
}

db_install_docker() {
    db_have_docker && return 0
    command -v docker >/dev/null 2>&1 && { _db_compose_missing; return 1; }
    ui_yesno "Install Docker" "Docker is not installed. Install it now with Docker's official script
(https://get.docker.com)? It adds Docker's package source and installs
docker and the compose plugin." || return 1
    clear
    echo "Installing Docker ..."
    if curl -fsSL https://get.docker.com | sh && db_have_docker; then
        log "OK   docker installed (get.docker.com)"; return 0
    fi
    log "FAIL docker install"
    ui_msg "Install Docker" "Docker could not be installed. Try by hand:
  curl -fsSL https://get.docker.com | sh
then come back to: Database > Install PostgreSQL."
    return 1
}

db_install() {
    db_install_docker || return 1
    db_load
    if ! docker network inspect "$DB_NET" >/dev/null 2>&1; then
        docker network create "$DB_NET" >/dev/null 2>&1 || {
            ui_msg "Database" "Could not create the Docker network $DB_NET."
            db_notify fail "PostgreSQL install FAILED: could not create network $DB_NET"; return 1; }
    fi
    DB_PORT=$(db_free_port)
    mkdir -p "$DB_DIR" "$DB_DATA"; chmod 700 "$DB_DIR"
    if [[ ! -s $DB_ENV ]]; then
        ( umask 077; printf 'POSTGRES_PASSWORD=%s%s\n' "$(db_new_password)" "$(db_new_password | cut -c1-8)" >"$DB_ENV" )
    fi
    chmod 600 "$DB_ENV"
    db_compose_text >"$DB_COMPOSE"
    db_save
    ui_info "Database" "Starting PostgreSQL ($DB_IMAGE) - the first start downloads it..."
    if db_compose up -d >/dev/null 2>&1 && db_wait_healthy; then
        log "database: PostgreSQL installed ($DB_IMAGE, port 127.0.0.1:$DB_PORT)"
        db_notify ok "PostgreSQL installed ($DB_IMAGE, port $DB_PORT)"
        ui_msg "Database" "PostgreSQL is running.
Apps in docker compose connect to host $DB_CT, port 5432, on the network $DB_NET.
Programs on this server use 127.0.0.1:$DB_PORT.
Next: Databases and DB users."
        return 0
    fi
    log "FAIL database: PostgreSQL did not start"
    db_notify fail "PostgreSQL install FAILED: it did not start"
    ui_msg "Database" "PostgreSQL did not start. See its log:
  docker logs $DB_CT"
    return 1
}

db_start()   { db_need_docker || return 1; db_compose up -d >/dev/null 2>&1 && db_wait_healthy && log "database: started"; }
db_stop()    { db_need_docker || return 1; db_compose stop >/dev/null 2>&1 && log "database: stopped"; }
db_restart() { db_need_docker || return 1; db_compose restart >/dev/null 2>&1 && db_wait_healthy && log "database: restarted"; }

# db_status_text  - screen text for Status
db_data_size() { du -sh "$DB_DATA" 2>/dev/null | cut -f1; }

db_status_text() {
    db_load
    echo "PostgreSQL : $(db_state || true)   image: $DB_IMAGE"
    echo "Apps       : host $DB_CT, port 5432, network $DB_NET"
    echo "This server: 127.0.0.1:$DB_PORT"
    echo "Last backup: $(cat "$STATE_DIR/db-last-backup" 2>/dev/null || echo never)"
    echo
    if [[ $(db_state) == healthy ]]; then
        echo "DATABASES (size)"
        db_sql <<<"SELECT datname || '  ' || pg_size_pretty(pg_database_size(datname)) FROM pg_database
                   WHERE NOT datistemplate AND datname <> 'postgres' ORDER BY 1;" | sed 's/^/  /'
        echo
        echo "USERS"
        db_sql <<<"SELECT rolname FROM pg_roles WHERE rolname <> 'postgres' AND rolname NOT LIKE 'pg\_%' ORDER BY 1;" | sed 's/^/  /'
    fi
}
