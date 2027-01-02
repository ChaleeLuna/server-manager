# shellcheck shell=bash
# =============================================================================
#  47-deploy/config.sh - paths, app settings (app.conf), names, free ports,
#                        hiding .env values in output
# =============================================================================

DP_APPS_DIR="$CONF_DIR/apps"                    # <app>/app.conf, .env, compose.server.yml
DP_SRV_NEW=/opt/apps DP_SRV_OLD=/srv/apps       # <app>/releases/<stamp>-<sha7>, <app>/current
DP_SRV=$(in_opt "$DP_SRV_NEW" "$DP_SRV_OLD")
DP_RUNNER_DIR=/opt/actions-runner               # <app>/ = one GitHub runner per app
DP_RUNNER_USER=gh-runner
DP_RUNNER_HOME=/var/lib/gh-runner
DP_SUDOERS=/etc/sudoers.d/server-manager-deploy
DP_WEB_NET=server-manager-web                   # cloudflared <-> public apps
DP_CF_CONF="$CONF_DIR/cloudflare.conf"
DP_CFD_DIR="$CONF_DIR/cloudflared"
DP_CFD_CT=server-manager-cloudflared
DP_HISTORY="$STATE_DIR/deploy-history.log"
DP_ERRORS="$STATE_DIR/deploy-errors"               # <app>/<time>.log: output of failed deploys
DP_TEMPLATE_DIR=/opt/server-manager             # where the template's workflow looks for this tool
DP_TEMPLATES=(                                  # key|template repo on GitHub|name in the menu
    "fastapi|ChaleeLuna/web-app-template|React (Vite) + Python FastAPI"
    "node|ChaleeLuna/web-app-template-node|React (Vite) + Node.js"
    "multi|ChaleeLuna/web-app-template-multi|Several React sites, each public or private + Python FastAPI")
DP_KEEP=5 DP_BUILD_TIMEOUT=1200 DP_WAIT=120 DP_POLL=3

APP_KEYS=(APP_REPO APP_BRANCH APP_COMPOSE APP_SERVICE APP_PORT APP_MODE APP_HOST
          APP_TS_PORT APP_LOCAL_PORT APP_HEALTH_PATH APP_DB)

dp_valid_app()    { [[ $1 =~ ^[a-z][a-z0-9-]{0,30}$ ]]; }
dp_valid_repo()   { [[ $1 =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; }
dp_valid_branch() { [[ $1 =~ ^[A-Za-z0-9._/-]+$ ]]; }
dp_valid_host()   { [[ $1 =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$ ]]; }
dp_valid_port()   { [[ $1 =~ ^[0-9]{1,5}$ ]] && (( $1 >= 1 && $1 <= 65535 )); }
dp_valid_path()   { [[ $1 =~ ^/[A-Za-z0-9._~/?=\&%-]*$ ]]; }
dp_valid_service(){ [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; }

dp_app_dir() { printf '%s/%s' "$DP_APPS_DIR" "$1"; }

dp_app_defaults() {
    APP_REPO="" APP_BRANCH=main APP_COMPOSE=docker-compose.prod.yml APP_SERVICE="" APP_PORT=""
    APP_MODE=none APP_HOST="" APP_TS_PORT="" APP_LOCAL_PORT="" APP_HEALTH_PATH=/ APP_DB=""
    APP_SITES=() DP_SITES_HERE="" DP_SITES_LABELLED=""       # further frontends, see sites.sh
    APP_LIMITS=()                                            # see limits.sh
}

# dp_app_load <app>  - APP_NAME + APP_* from app.conf; only known keys with good values
dp_app_load() {
    dp_valid_app "${1:-}" || return 1
    APP_NAME=$1
    dp_app_defaults
    local f; f="$(dp_app_dir "$1")/app.conf"
    [[ -f $f ]] || return 1
    local k v ok sites=() limits=()
    while IFS='=' read -r k v; do
        case $k in
            APP_REPO)        dp_valid_repo "$v" ;;
            APP_BRANCH)      dp_valid_branch "$v" ;;
            APP_COMPOSE)     [[ $v =~ ^[A-Za-z0-9._/-]+$ && $v != *..* ]] ;;
            APP_SERVICE)     dp_valid_service "$v" ;;
            APP_PORT|APP_TS_PORT|APP_LOCAL_PORT) dp_valid_port "$v" ;;
            APP_MODE)        [[ $v == public || $v == private || $v == none ]] ;;
            APP_HOST)        dp_valid_host "$v" ;;
            APP_HEALTH_PATH) dp_valid_path "$v" ;;
            APP_DB)          db_valid_name "$v" ;;
            APP_SITE)        sites+=("$v"); false ;;
            APP_LIMIT)       limits+=("$v"); false ;;
            *)               false ;;
        esac && ok=1 || ok=""
        [[ -n $ok ]] && printf -v "$k" '%s' "$v"
    done <"$f"
    for v in "${sites[@]}"; do dp_site_line "${v%%|*}" >/dev/null || dp_site_set "$v"; done
    for v in "${limits[@]}"; do _dp_limit_load "$v"; done
    return 0
}

dp_app_save() {
    local d k; d=$(dp_app_dir "$APP_NAME")
    mkdir -p "$d"; chmod 700 "$d"
    ( umask 077
      { echo "# server-manager app settings: $APP_NAME"
        for k in "${APP_KEYS[@]}"; do printf '%s=%s\n' "$k" "${!k}"; done
        for k in "${APP_SITES[@]}"; do printf 'APP_SITE=%s\n' "$k"; done
        for k in "${APP_LIMITS[@]}"; do printf 'APP_LIMIT=%s\n' "$k"; done; } >"$d/app.conf" )
    chmod 600 "$d/app.conf"
}

# dp_app_edit <function> <args...>  - changes a saved app: reads its settings again, runs the
# function on them and saves, so that what another menu or a deploy saved meanwhile stays. The
# function then also runs on the loaded settings
dp_app_edit() {
    mkdir -p "$STATE_DIR"
    ( flock -w 10 8 && dp_app_load "$APP_NAME" && "$@" && dp_app_save ) 8>>"$STATE_DIR/settings-$APP_NAME.lock" || return 1
    "$@"
}

# dp_app_set <key> <value> [<key> <value>]...  - for dp_app_edit
dp_app_set() { while (( $# > 1 )); do printf -v "$1" '%s' "$2"; shift 2; done; }

dp_list_apps() {
    local f
    for f in "$DP_APPS_DIR"/*/app.conf; do
        [[ -f $f ]] || continue
        f=${f%/app.conf}; f=${f##*/}
        dp_valid_app "$f" && echo "$f"
    done | sort
}

# dp_free_port <start>  - first port not listening and not given to an app or the website
dp_free_port() {
    local p=$1 taken
    taken=$(cat "$DP_APPS_DIR"/*/app.conf "$CONF_DIR/web.conf" 2>/dev/null | sed -nE 's/^(APP_LOCAL_|APP_TS_|WB_LOCAL_|WB_)PORT=([0-9]+)$/\2/p')
    taken+=$'\n'$({ sed -n 's/^APP_SITE=//p' "$DP_APPS_DIR"/*/app.conf 2>/dev/null
        (( ${#APP_SITES[@]} == 0 )) || dp_site_list; } | awk -F'|' '{print $5; print $6}')     # these may not be saved yet
    while (( p <= 65535 )); do
        if [[ -z $(ss -ltnH "sport = :$p" 2>/dev/null) ]] && ! grep -qx "$p" <<<"$taken"; then echo "$p"; return 0; fi
        p=$(( p + 1 ))
    done
    return 1
}

dp_db_name() { printf '%s' "${1//-/_}"; }

# dp_env_values <env file>  - the values of 6+ characters in it, one per line
dp_env_values() {
    [[ -f $1 ]] || return 0
    awk '{
            sub(/\r$/, ""); if ($0 ~ /^[ \t]*(#|$)/) next
            sub(/^[ \t]*export[ \t]+/, "")
            i = index($0, "="); if (!i) next
            v = substr($0, i + 1); sub(/^[ \t]+/, "", v)
            q = substr(v, 1, 1)
            if (q == "\"" || q == "\047") {              # quoted: up to the closing quote
                j = index(substr(v, 2), q); if (j) v = substr(v, 2, j - 1); else v = substr(v, 2)
            } else {                                       # unquoted: drop " # comment", trim
                sub(/[ \t]+#.*$/, "", v); sub(/[ \t]+$/, "", v)
            }
            if (length(v) >= 6) print v }' "$1"
}

# mask_values <values file>  - stdin -> stdout, each line of the file that is found in the
# text becomes ***; the longest first, so no end of a longer value is left over
mask_values() {
    local aw=(awk)                                   # mawk reads ahead unless told not to
    awk -W version </dev/null 2>/dev/null | grep -qi mawk && aw=(awk -W interactive)
    "${aw[@]}" 'part == 1 { if (length($0)) vals[++n] = $0; next }
         !sorted { sorted = 1
           for (a = 2; a <= n; a++) { v = vals[a]
               for (b = a - 1; b > 0 && length(vals[b]) < length(v); b--) vals[b + 1] = vals[b]
               vals[b + 1] = v } }
         { line = $0
           for (k = 1; k <= n; k++) {
               out = ""
               while ((p = index(line, vals[k])) > 0) { out = out substr(line, 1, p - 1) "***"; line = substr(line, p + length(vals[k])) }
               line = out line }
           print line; fflush() }' part=1 "$1" part=2 -
}

# dp_mask <app>  - stdin -> stdout, each .env value of 6+ characters becomes ***
dp_mask() {
    local env; env="$(dp_app_dir "$1")/.env"
    [[ -f $env ]] || { cat; return; }
    mask_values <(dp_env_values "$env")
}

_dp_have() { command -v "$1" >/dev/null 2>&1; }

# dp_need_jq  - installs jq when missing
dp_need_jq() {
    _dp_have jq && return 0
    run_visible "Installing jq" apt-get install -y jq
}

# dp_need_git  - installs git when missing (without it the runner's checkout is a plain
# download with no history, and a deploy cannot tell which commit it has)
dp_need_git() {
    _dp_have git && return 0
    run_visible "Installing git" apt-get install -y git
}
