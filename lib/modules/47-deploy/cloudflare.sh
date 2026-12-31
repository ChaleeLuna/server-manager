# shellcheck shell=bash
# =============================================================================
#  47-deploy/cloudflare.sh - one Cloudflare Tunnel per server, run by a cloudflared
#  container; hostnames (routes + DNS) made through the Cloudflare API; quick
#  trycloudflare.com test links
# =============================================================================

DP_CF_API=https://api.cloudflare.com/client/v4
CF_KEYS=(CF_TOKEN CF_ACCOUNT CF_TUNNEL_ID CF_TUNNEL_NAME)

dp_cf_load() {
    CF_TOKEN="" CF_ACCOUNT="" CF_TUNNEL_ID="" CF_TUNNEL_NAME=""
    [[ -f $DP_CF_CONF ]] || return 1
    local k v
    while IFS='=' read -r k v; do
        case $k in
            CF_TOKEN)       [[ $v =~ ^[A-Za-z0-9_-]+$ ]] && CF_TOKEN=$v ;;
            CF_ACCOUNT|CF_TUNNEL_ID) [[ $v =~ ^[A-Za-z0-9-]+$ ]] && printf -v "$k" '%s' "$v" ;;
            CF_TUNNEL_NAME) [[ $v =~ ^[A-Za-z0-9._-]+$ ]] && CF_TUNNEL_NAME=$v ;;
        esac
    done <"$DP_CF_CONF"
    return 0
}

# dp_cf_save [file]  - default $DP_CF_CONF; mode 600
dp_cf_save() {
    local f=${1:-$DP_CF_CONF} k
    mkdir -p "$(dirname "$f")"
    ( umask 077; for k in "${CF_KEYS[@]}"; do printf '%s=%s\n' "$k" "${!k}"; done >"$f" )
    chmod 600 "$f"
}

dp_cf_ready() { [[ -z ${CF_TOKEN:-} ]] && dp_cf_load; [[ -n ${CF_TOKEN:-} && -n ${CF_TUNNEL_ID:-} ]]; }

# dp_cf_api METHOD PATH [json]  - reply in DP_CF_REPLY (call it directly, not in $(...),
# so DP_CF_ERROR reaches the caller); 0 only when "success": true. The token goes in a
# header read from a pipe, never on the command line. POST is not retried: a create that
# timed out may have worked.
dp_cf_api() {
    local m=$1 path=$2 body="${3:-}" out try tries=2
    DP_CF_ERROR="" DP_CF_REPLY=""
    [[ $m == POST ]] && tries=1
    for (( try = 1; try <= tries; try++ )); do
        if [[ -n $body ]]; then
            out=$(printf '%s' "$body" | curl -sS -m 30 -X "$m" \
                --header @<(printf 'Authorization: Bearer %s\n' "$CF_TOKEN") \
                -H 'Content-Type: application/json' --data @- "$DP_CF_API$path" 2>/dev/null)
        else
            out=$(curl -sS -m 30 -X "$m" \
                --header @<(printf 'Authorization: Bearer %s\n' "$CF_TOKEN") \
                -H 'Content-Type: application/json' "$DP_CF_API$path" 2>/dev/null)
        fi && break
        out=""
    done
    DP_CF_REPLY=$out
    if [[ -z $out ]]; then DP_CF_ERROR="no answer from Cloudflare"; return 1; fi
    if [[ $(jq -r '.success' <<<"$out" 2>/dev/null) == true ]]; then return 0; fi
    DP_CF_ERROR=$(jq -r '.errors[0].message // "Cloudflare refused the request"' <<<"$out" 2>/dev/null)
    [[ -n $DP_CF_ERROR ]] || DP_CF_ERROR="Cloudflare refused the request"
    return 1
}

# dp_cf_zones  - DP_CF_ZONES = "<id> <name>" per domain the token can see (also printed)
dp_cf_zones() {
    DP_CF_ZONES=""
    dp_cf_api GET "/zones?per_page=50" || return 1
    DP_CF_ZONES=$(jq -r '.result[] | "\(.id) \(.name)"' <<<"$DP_CF_REPLY")
    printf '%s\n' "$DP_CF_ZONES"
}

# dp_cf_zone_for <host>  - DP_CF_ZONE (also printed) = id of the longest zone the host is in;
# 1 = no such zone, 2 = Cloudflare error (DP_CF_ERROR)
dp_cf_zone_for() {
    local h=$1 id name best="" bestlen=0
    DP_CF_ZONE=""
    dp_cf_zones >/dev/null || return 2
    while read -r id name; do
        [[ -n $name ]] || continue
        if [[ $h == "$name" || $h == *".$name" ]] && (( ${#name} > bestlen )); then best=$id bestlen=${#name}; fi
    done <<<"$DP_CF_ZONES"
    [[ -n $best ]] || return 1
    DP_CF_ZONE=$best
    echo "$best"
}

dp_cfd_compose_text() {
    cat <<EOT
# written by server-manager - Cloudflare Tunnel for this server
services:
  cloudflared:
    image: cloudflare/cloudflared:latest
    container_name: $DP_CFD_CT
    command: tunnel --no-autoupdate run
    env_file: tunnel.env
    restart: unless-stopped
    networks:
      - $DP_WEB_NET
networks:
  $DP_WEB_NET:
    external: true
EOT
}

dp_cfd_compose() { docker compose --project-directory "$DP_CFD_DIR" -f "$DP_CFD_DIR/compose.yml" "$@"; }

# _dp_cf_fail  - back to the saved settings, keeping the error
_dp_cf_fail() { local e=$DP_CF_ERROR; dp_cf_load; DP_CF_ERROR=$e; return 1; }

# dp_cf_connect <api-token>  - checks the token, finds or makes this server's tunnel,
# starts cloudflared; a bad token leaves the old settings as they were
dp_cf_connect() {
    local tok=$1 r name tid run
    dp_need_jq || { DP_CF_ERROR="jq could not be installed"; return 1; }
    [[ $tok =~ ^[A-Za-z0-9_-]+$ ]] || { DP_CF_ERROR="that does not look like a Cloudflare API token"; return 1; }
    CF_TOKEN=$tok CF_ACCOUNT="" CF_TUNNEL_ID="" CF_TUNNEL_NAME=""
    dp_cf_api GET /user/tokens/verify || { _dp_cf_fail; return 1; }
    dp_cf_api GET "/zones?per_page=50" || { _dp_cf_fail; return 1; }; r=$DP_CF_REPLY
    CF_ACCOUNT=$(jq -r '.result[0].account.id // empty' <<<"$r")
    if [[ -z $CF_ACCOUNT ]]; then DP_CF_ERROR="the token sees no domain - add your domain to Cloudflare and give the token Zone access"; _dp_cf_fail; return 1; fi
    name="server-manager-$(hostname)"
    dp_cf_api GET "/accounts/$CF_ACCOUNT/cfd_tunnel?name=$name&is_deleted=false" || { _dp_cf_fail; return 1; }; r=$DP_CF_REPLY
    tid=$(jq -r '.result[0].id // empty' <<<"$r")
    if [[ -z $tid ]]; then
        dp_cf_api POST "/accounts/$CF_ACCOUNT/cfd_tunnel" "{\"name\":\"$name\",\"config_src\":\"cloudflare\"}" || { _dp_cf_fail; return 1; }; r=$DP_CF_REPLY
        tid=$(jq -r '.result.id // empty' <<<"$r")
    fi
    [[ $tid =~ ^[A-Za-z0-9-]+$ ]] || { DP_CF_ERROR="Cloudflare did not return a tunnel id"; _dp_cf_fail; return 1; }
    dp_cf_api GET "/accounts/$CF_ACCOUNT/cfd_tunnel/$tid/token" || { _dp_cf_fail; return 1; }; r=$DP_CF_REPLY
    run=$(jq -r '.result // empty' <<<"$r")
    [[ -n $run ]] || { DP_CF_ERROR="Cloudflare did not return the tunnel token"; _dp_cf_fail; return 1; }
    CF_TUNNEL_ID=$tid CF_TUNNEL_NAME=$name

    mkdir -p "$DP_CFD_DIR"; chmod 700 "$DP_CFD_DIR"
    ( umask 077; printf 'TUNNEL_TOKEN=%s\n' "$run" >"$DP_CFD_DIR/tunnel.env" ); chmod 600 "$DP_CFD_DIR/tunnel.env"
    dp_cfd_compose_text >"$DP_CFD_DIR/compose.yml"
    docker network inspect "$DP_WEB_NET" >/dev/null 2>&1 || docker network create "$DP_WEB_NET" >/dev/null 2>&1
    if ! dp_cfd_compose up -d >/dev/null 2>&1; then DP_CF_ERROR="cloudflared did not start (docker compose up failed)"; _dp_cf_fail; return 1; fi
    dp_cf_save "$DP_CF_CONF.new" && mv -f "$DP_CF_CONF.new" "$DP_CF_CONF"
    log "deploy: Cloudflare connected (tunnel $name)"
    dp_cf_apply_ingress >/dev/null 2>&1
    return 0
}

# dp_cf_ingress_json  - the tunnel routes for every public frontend with a hostname
dp_cf_ingress_json() {
    local a s port mode host
    for a in $(dp_list_apps); do
        ( dp_app_load "$a" || exit
          while IFS='|' read -r s port mode host _; do
              [[ $mode == public && -n $host && -n $port ]] && printf '%s\t%s\n' "$host" "http://$(dp_site_alias "$s"):$port"
          done < <(dp_site_list) )
    done | jq -R -s -c '[split("\n")[] | select(length > 0) | split("\t") | {hostname: .[0], service: .[1]}]
                        | {config: {ingress: (. + [{service: "http_status:404"}])}}'
}

dp_cf_apply_ingress() {
    dp_cf_ready || return 0
    dp_cf_api PUT "/accounts/$CF_ACCOUNT/cfd_tunnel/$CF_TUNNEL_ID/configurations" "$(dp_cf_ingress_json)"
}

# _dp_cf_record <host>  - DP_CF_REC_ZONE, DP_CF_REC_ID, DP_CF_REC_CONTENT, DP_CF_REC_COMMENT
# (id empty = no record); 1 + DP_CF_ERROR on error (the Cloudflare reason is kept)
_dp_cf_record() {
    local rc
    DP_CF_REC_ZONE="" DP_CF_REC_ID="" DP_CF_REC_CONTENT="" DP_CF_REC_COMMENT=""
    dp_cf_zone_for "$1" >/dev/null; rc=$?
    if (( rc == 1 )); then DP_CF_ERROR="$1 is not in a domain this Cloudflare token can see"; return 1; fi
    (( rc == 0 )) || return 1
    DP_CF_REC_ZONE=$DP_CF_ZONE
    dp_cf_api GET "/zones/$DP_CF_REC_ZONE/dns_records?name=$1" || return 1
    IFS=$'\t' read -r DP_CF_REC_ID DP_CF_REC_CONTENT DP_CF_REC_COMMENT < <(jq -r \
        '.result[0] | select(.) | [.id, .content, (.comment // "")] | @tsv' <<<"$DP_CF_REPLY")
    return 0
}

# dp_cf_dns_add <host>  - proxied CNAME to this tunnel; never changes someone else's record
dp_cf_dns_add() {
    local h=$1 err target="$CF_TUNNEL_ID.cfargotunnel.com"
    _dp_cf_record "$h" || return 1
    if [[ -n $DP_CF_REC_ID ]]; then
        [[ $DP_CF_REC_CONTENT == "$target" ]] && return 0
        DP_CF_ERROR="a DNS record for $h already exists and points elsewhere - not changed"; return 1
    fi
    if ! dp_cf_api POST "/zones/$DP_CF_REC_ZONE/dns_records" \
        "{\"type\":\"CNAME\",\"name\":\"$h\",\"content\":\"$target\",\"proxied\":true,\"comment\":\"server-manager\"}"; then
        err=$DP_CF_ERROR                      # a create that timed out may still have worked
        if ! _dp_cf_record "$h" || [[ $DP_CF_REC_CONTENT != "$target" ]]; then
            DP_CF_ERROR=$err; return 1
        fi
    fi
    log "deploy: DNS $h -> tunnel"
}

# dp_cf_dns_del <host>  - only this tool's record (its comment) pointing at this tunnel
dp_cf_dns_del() {
    local h=$1
    _dp_cf_record "$h" || return 1
    [[ -n $DP_CF_REC_ID && $DP_CF_REC_CONTENT == "$CF_TUNNEL_ID.cfargotunnel.com" \
        && $DP_CF_REC_COMMENT == server-manager ]] || return 0
    dp_cf_api DELETE "/zones/$DP_CF_REC_ZONE/dns_records/$DP_CF_REC_ID" || return 1
    log "deploy: DNS $h removed"
}

# dp_quick_start <app> [frontend]  - temporary https://*.trycloudflare.com address; prints it
dp_quick_start() {
    local ct="server-manager-quick-$1" i url s port
    dp_app_load "$1" || return 1
    s=${2:-$APP_SERVICE}; port=$(dp_site_line "$s" | cut -d'|' -f2)
    [[ $s == "$APP_SERVICE" ]] || ct+=".$s"
    docker rm -f "$ct" >/dev/null 2>&1
    docker network inspect "$DP_WEB_NET" >/dev/null 2>&1 || docker network create "$DP_WEB_NET" >/dev/null 2>&1
    docker run -d --name "$ct" --restart unless-stopped --network "$DP_WEB_NET" cloudflare/cloudflared:latest \
        tunnel --no-autoupdate --url "http://$(dp_site_alias "$s"):$port" >/dev/null 2>&1 || return 1
    for i in $(seq 1 15); do
        url=$(docker logs "$ct" 2>&1 | grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' | head -n1)
        [[ -n $url ]] && { echo "$url"; log "deploy: quick test link for $1"; return 0; }
        sleep 2
    done
    return 1
}
# dp_quick_stop <app> [further frontend]
dp_quick_stop() { docker rm -f "server-manager-quick-$1${2:+.$2}" >/dev/null 2>&1; return 0; }

# dp_quick_stop_all <app>  - of every frontend it has
dp_quick_stop_all() {
    local s
    dp_quick_stop "$1"
    for s in $( dp_app_load "$1" && printf '%s\n' "${APP_SITES[@]%%|*}" ); do dp_quick_stop "$1" "$s"; done
}

# dp_quick_list  - apps that have a quick test link running, one per line
dp_quick_list() {
    docker ps --filter name=server-manager-quick- --format '{{.Names}}' 2>/dev/null |
        sed -n 's/^server-manager-quick-//p' | sort
}

# dp_cf_disconnect yes|no  - removes this tool's DNS records and cloudflared; "yes" also
# deletes the tunnel in Cloudflare. 1 + DP_CF_ERROR when that delete failed (the local
# settings are removed anyway)
dp_cf_disconnect() {
    local a h rc=0 err=""
    dp_cf_ready || return 0
    for a in $(dp_list_apps); do
        for h in $( dp_app_load "$a" && dp_site_list | awk -F'|' '$3 == "public" {print $4}' ); do dp_cf_dns_del "$h"; done
    done
    [[ -f $DP_CFD_DIR/compose.yml ]] && dp_cfd_compose down >/dev/null 2>&1
    if [[ $1 == yes ]] && ! dp_cf_api DELETE "/accounts/$CF_ACCOUNT/cfd_tunnel/$CF_TUNNEL_ID"; then
        rc=1 err="could not delete tunnel $CF_TUNNEL_NAME in Cloudflare ($DP_CF_ERROR) - delete it in the Cloudflare dashboard"
    fi
    rm -rf -- "${DP_CFD_DIR:?}"; rm -f -- "$DP_CF_CONF"
    CF_TOKEN="" CF_ACCOUNT="" CF_TUNNEL_ID="" CF_TUNNEL_NAME=""
    log "deploy: Cloudflare disconnected"
    DP_CF_ERROR=$err
    return $rc
}
