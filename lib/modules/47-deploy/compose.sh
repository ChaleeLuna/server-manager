# shellcheck shell=bash
# =============================================================================
#  47-deploy/compose.sh - the tool's own compose override (ports, networks) and
#                         the checks run on the app's compose file before a deploy
# =============================================================================

# dp_override_text <service...>  - compose.server.yml for the loaded app; the
# arguments are all services of the repo's compose file. Services named in DP_NONET
# (space-separated) use network_mode, so they get no networks (compose refuses both).
# Frontends are the services in DP_SITES_HERE (dp_sites_sync); not set: the main one
dp_override_text() {
    local s nets=() n nonet mode loc port limit
    for s in "$@"; do
        _dp_here "$s" && [[ $(dp_site_line "$s" | cut -d'|' -f3) == public ]] && { nets+=("$DP_WEB_NET"); break; }
    done
    [[ -n $APP_DB ]] && nets+=("$DB_NET")
    echo "# written by server-manager on every deploy - do not edit"
    echo "services:"
    for s in "$@"; do
        nonet=""; [[ " ${DP_NONET:-} " == *" $s "* ]] && nonet=1
        mode="" loc="" port=""
        _dp_here "$s" && IFS='|' read -r _ port mode _ _ loc _ < <(dp_site_line "$s")
        limit=$(dp_limit_yaml "$s")
        [[ -n $mode || -n $limit || ( -n $APP_DB && -z $nonet ) ]] || continue
        echo "  $s:"
        if [[ -n $mode ]]; then
            echo "    ports: !override [\"127.0.0.1:$loc:$port\"]"
            # the template's nginx opens /api/internal only for "private"
            [[ " ${DP_SITES_LABELLED:-} " == *" $s "* ]] && echo "    environment: { FRONTEND_ACCESS: \"$mode\" }"
        fi
        [[ -z $limit ]] || printf '%s\n' "$limit"
        if [[ -z $nonet ]] && [[ $mode == public || -n $APP_DB ]]; then
            echo "    networks:"
            echo "      default: {}"
            if [[ $mode == public ]]; then
                echo "      $DP_WEB_NET:"
                echo "        aliases: [$(dp_site_alias "$s")]"
            fi
            [[ -n $APP_DB ]] && echo "      $DB_NET: {}"
        fi
    done
    if (( ${#nets[@]} )); then
        echo "networks:"
        for n in "${nets[@]}"; do echo "  $n:"; echo "    external: true"; done
    fi
}

# _dp_here <service>  - it is a frontend of the release the override is written for
_dp_here() { [[ " ${DP_SITES_HERE:-$APP_SERVICE} " == *" $1 "* ]]; }

# dp_compose <release> <args...>  - docker compose for the loaded app's project
dp_compose() {
    local rel=$1; shift
    docker compose -p "sm-$APP_NAME" --project-directory "$rel" -f "$rel/$APP_COMPOSE" \
        -f "$(dp_app_dir "$APP_NAME")/compose.server.yml" "$@"
}

# dp_compose_version_ok  - compose 2.24.4+ is needed for "!override"
dp_compose_version_ok() {
    local v maj min pat
    v=$(docker compose version --short 2>/dev/null); v=${v#v}
    IFS=. read -r maj min pat <<<"$v"; pat=${pat%%[!0-9]*}
    if [[ $maj =~ ^[0-9]+$ && $min =~ ^[0-9]+$ ]] &&
       (( maj > 2 || (maj == 2 && (min > 24 || (min == 24 && ${pat:-0} >= 4))) )); then return 0; fi
    DP_REASON="docker compose 2.24.4 or newer is needed (have ${v:-none}) - update Docker"
    return 1
}

# dp_services <release>  - services of the repo's compose file alone
dp_services() { docker compose --project-directory "$1" -f "$1/$APP_COMPOSE" config --services 2>/dev/null; }

# dp_check_compose <release>  - 1 + DP_REASON when the app could be reached from
# outside or the service is missing; warnings (printed) for data inside the release
dp_check_compose() {
    local rel=$1 json err line kind s x
    DP_REASON=""
    err=$(mktemp)
    if ! json=$(dp_compose "$rel" config --format json 2>"$err"); then
        DP_REASON="the compose file has an error: $(head -n3 "$err" | tr '\n' ' ')"; rm -f "$err"; return 1
    fi
    rm -f "$err"
    if ! jq -e --arg s "$APP_SERVICE" '.services | has($s)' >/dev/null 2>&1 <<<"$json"; then
        DP_REASON="service $APP_SERVICE is not in $APP_COMPOSE"; return 1
    fi
    while IFS=$'\t' read -r kind s x; do
        case $kind in
            HOST) DP_REASON="service $s uses network_mode: host - the app would skip the firewall"; return 1 ;;
            PORT) DP_REASON="service $s publishes port $x to the outside - remove it or bind it to 127.0.0.1"; return 1 ;;
            BIND) echo "WARNING: $s mounts $x from the release folder - it starts empty on every deploy; use a named volume or an absolute path" ;;
        esac
    done < <(jq -r --arg rel "$rel/" '
        .services | to_entries[] | .key as $s | .value |
        ( if .network_mode == "host" then ["HOST", $s, ""] else empty end ),
        ( (.ports // [])[] | select((.host_ip // "") != "127.0.0.1" and (.host_ip // "") != "::1")
            | ["PORT", $s, ((.published // .target) | tostring)] ),
        ( (.volumes // [])[] | select(.type == "bind" and ((.source // "") | startswith($rel)))
            | ["BIND", $s, .source] )
        | @tsv' <<<"$json" | sort -s -k1,1r)
    return 0
}

# dp_ensure_networks  - the external networks the override uses
dp_ensure_networks() {
    local n
    for n in "$DP_WEB_NET" ${APP_DB:+"$DB_NET"}; do
        docker network inspect "$n" >/dev/null 2>&1 || docker network create "$n" >/dev/null 2>&1 ||
            docker network inspect "$n" >/dev/null 2>&1 || {      # another app's deploy just made it
            DP_REASON="could not create the Docker network $n"; return 1; }
    done
}
