# shellcheck shell=bash
# =============================================================================
#  45-database/sql.sh - databases, DB users, saved passwords, connection info
#  Names are checked with db_valid_name before they reach SQL; passwords go to
#  psql on stdin (never on a command line) and never into logs or Telegram.
# =============================================================================

db_list_dbs() {
    db_sql <<<"SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres' ORDER BY 1;"
}
db_list_users() {
    db_sql <<<"SELECT rolname FROM pg_roles WHERE rolname <> 'postgres' AND rolname NOT LIKE 'pg\_%' ORDER BY 1;"
}
db_db_exists()   { db_valid_name "$1" || return 1; [[ -n $(db_sql <<<"SELECT 1 FROM pg_database WHERE datname = '$1';") ]]; }
db_user_exists() { db_valid_name "$1" || return 1; [[ -n $(db_sql <<<"SELECT 1 FROM pg_roles WHERE rolname = '$1';") ]]; }

# letters and digits only, so it can go into a postgresql:// URL as it is
db_new_password() {
    local p=""
    while (( ${#p} < 24 )); do p+=$(LC_ALL=C tr -dc 'A-HJ-NP-Za-km-z2-9' </dev/urandom | head -c 24); done
    printf '%s' "${p:0:24}"
}

# --- saved passwords: "user database password", mode 600 -------------------------
db_creds_del() {
    [[ -f $DB_CREDS ]] || return 0
    local tmp; tmp=$(mktemp)
    awk -v u="$1" '$1 != u' "$DB_CREDS" >"$tmp"; cat "$tmp" >"$DB_CREDS"; rm -f "$tmp"
}
db_creds_set() { # user db password
    mkdir -p "$DB_DIR"; ( umask 077; touch "$DB_CREDS" ); chmod 600 "$DB_CREDS"
    db_creds_del "$1"
    printf '%s %s %s\n' "$1" "$2" "$3" >>"$DB_CREDS"
}
db_creds_get() { [[ -f $DB_CREDS ]] && awk -v u="$1" '$1 == u {print $2, $3; exit}' "$DB_CREDS"; }

# --- databases ----------------------------------------------------------------------
db_create_db() { # name [owner]
    local d="$1" o="${2:-postgres}"
    if ! db_valid_name "$d" || { [[ $o != postgres ]] && ! db_valid_name "$o"; }; then
        ui_msg "Database" "Names use small letters, digits and _ (start with a letter), not postgres/template0/template1."
        return 1
    fi
    if db_sql >/dev/null 2>&1 <<<"CREATE DATABASE $d OWNER $o;"; then
        log "database: created database $d (owner $o)"
        db_notify ok "Database created: $d"
        return 0
    fi
    log "FAIL database: create database $d"
    db_notify fail "Create database FAILED: $d"
    ui_msg "Database" "Could not create database $d (does it exist already?)."
    return 1
}

# db_drop_db <name>  - the caller takes a backup first
db_drop_db() {
    db_valid_name "$1" || return 1
    if db_sql >/dev/null 2>&1 <<EOF
DROP DATABASE $1 WITH (FORCE);
EOF
    then log "database: deleted database $1"; return 0; fi
    log "FAIL database: delete database $1"; return 1
}

# --- users --------------------------------------------------------------------------
# db_create_user <user> [db]  - prints the new password; db is created (owned by the
# user) when missing, else the user gets all rights on it
db_create_user() {
    local u="$1" d="${2:-}" p sql
    db_valid_name "$u" && { [[ -z $d ]] || db_valid_name "$d"; } || {
        ui_msg "Database" "Names use small letters, digits and _ (start with a letter), not postgres/template0/template1."
        return 1; }
    p=$(db_new_password)
    if ! db_sql >/dev/null 2>&1 <<<"CREATE ROLE $u LOGIN PASSWORD '$p';"; then
        log "FAIL database: create user $u"
        db_notify fail "Create database user FAILED: $u"
        ui_msg "Database" "Could not create user $u (does it exist already?)."
        return 1
    fi
    if [[ -n $d ]]; then
        if db_db_exists "$d"; then
            sql="GRANT ALL ON DATABASE $d TO $u;"
            db_sql >/dev/null 2>&1 <<<"$sql" && db_sql "$d" >/dev/null 2>&1 <<<"GRANT ALL ON SCHEMA public TO $u;"
        else
            db_sql >/dev/null 2>&1 <<<"CREATE DATABASE $d OWNER $u;"
        fi && db_sql >/dev/null 2>&1 <<<"REVOKE CONNECT ON DATABASE $d FROM PUBLIC; GRANT CONNECT ON DATABASE $d TO $u;" || { db_notify fail "Create database user FAILED: $u (rights on $d)"
                 ui_msg "Database" "User $u was created, but giving it database $d failed."; }
    fi
    db_creds_set "$u" "${d:--}" "$p"
    log "database: created user $u${d:+ (database $d)}"
    db_notify ok "Database user created: $u${d:+ (database $d)}"
    printf '%s' "$p"
}

db_set_password() { # user  -> prints the new password
    local u="$1" p d
    db_valid_name "$u" || return 1
    p=$(db_new_password)
    db_sql >/dev/null 2>&1 <<<"ALTER ROLE $u PASSWORD '$p';" || { log "FAIL database: password of $u"; return 1; }
    read -r d _ <<<"$(db_creds_get "$u")"
    db_creds_set "$u" "${d:--}" "$p"
    log "database: new password for user $u"
    printf '%s' "$p"
}

db_drop_user() {
    local u="$1" d
    db_valid_name "$u" || return 1
    for d in postgres $(db_list_dbs 2>/dev/null); do
        db_sql "$d" >/dev/null 2>&1 <<<"REASSIGN OWNED BY $u TO postgres; DROP OWNED BY $u;"
    done
    if db_sql >/dev/null 2>&1 <<<"DROP ROLE $u;"; then
        db_creds_del "$u"; log "database: deleted user $u"; return 0
    fi
    log "FAIL database: delete user $u"; return 1
}

# db_conn_text <user>  - how apps connect (shown on screen only)
db_conn_text() {
    local u="$1" d p
    read -r d p <<<"$(db_creds_get "$u")"
    if [[ -z $p ]]; then
        echo "No saved password for $u - use Change password to make a new one."; return
    fi
    [[ $d == - ]] && d=postgres
    cat <<EOF
APPS IN DOCKER COMPOSE (recommended)
  postgresql://$u:$p@$DB_CT:5432/$d

  Add to the app's compose file:
    services:
      app:
        networks:
          - $DB_NET
    networks:
      $DB_NET:
        external: true

PROGRAMS ON THIS SERVER
  postgresql://$u:$p@127.0.0.1:$DB_PORT/$d

  host $DB_CT (in Docker) or 127.0.0.1:$DB_PORT (this server)
  database $d   user $u   password $p
EOF
}
