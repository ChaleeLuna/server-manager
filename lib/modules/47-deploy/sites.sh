# shellcheck shell=bash
# =============================================================================
#  47-deploy/sites.sh - an app with several frontends: the main one is in the APP_*
#  settings, each further one is a line in APP_SITES (APP_SITE= in app.conf):
#      service|port|mode|host|tailscale port|local port|health path
# =============================================================================

dp_valid_label() { [[ $1 =~ ^[a-z][a-z0-9-]{0,30}$ ]]; }

dp_valid_site() {
    local s port mode host ts loc path
    [[ $1 =~ ^([^|]*\|){6}[^|]+$ ]] || return 1
    IFS='|' read -r s port mode host ts loc path <<<"$1"
    dp_valid_label "$s" && dp_valid_port "$port" && [[ $mode == public || $mode == private || $mode == none ]] &&
        { [[ -z $host ]] || dp_valid_host "$host"; } && { [[ -z $ts ]] || dp_valid_port "$ts"; } &&
        { [[ -z $loc ]] || dp_valid_port "$loc"; } && dp_valid_path "$path"
}

# dp_site_list  - every frontend of the loaded app, the main one first
dp_site_list() {
    printf '%s|%s|%s|%s|%s|%s|%s\n' "$APP_SERVICE" "$APP_PORT" "$APP_MODE" "$APP_HOST" "$APP_TS_PORT" "$APP_LOCAL_PORT" "$APP_HEALTH_PATH"
    (( ${#APP_SITES[@]} == 0 )) || printf '%s\n' "${APP_SITES[@]}"
}

# dp_site_line <service>  - its line; 1 = no such frontend
dp_site_line() { dp_site_list | awk -F'|' -v s="$1" '$1 == s {print; f = 1; exit} END {exit !f}'; }

# dp_site_set <line>  - adds or replaces a frontend, in memory only
dp_site_set() {
    local i s=${1%%|*}
    dp_valid_site "$1" || return 1
    if [[ $s == "$APP_SERVICE" ]]; then
        IFS='|' read -r _ APP_PORT APP_MODE APP_HOST APP_TS_PORT APP_LOCAL_PORT APP_HEALTH_PATH <<<"$1"; return 0
    fi
    for i in "${!APP_SITES[@]}"; do
        [[ ${APP_SITES[$i]%%|*} == "$s" ]] && { APP_SITES[$i]=$1; return 0; }
    done
    APP_SITES+=("$1")
}

dp_site_del() {
    local l keep=()
    for l in "${APP_SITES[@]}"; do [[ ${l%%|*} == "$1" ]] || keep+=("$l"); done
    APP_SITES=("${keep[@]}")
}

# dp_site_use <service>  - this frontend's settings in APP_*, all others in APP_SITES, so
# that code for one frontend works on it. Only in a subshell: never save the app after it
dp_site_use() {
    local line main
    line=$(dp_site_line "$1") || return 1
    [[ $1 == "$APP_SERVICE" ]] && return 0
    main=$(dp_site_list | head -n1)
    dp_site_del "$1"; APP_SITES=("$main" "${APP_SITES[@]}")
    APP_SERVICE=$1; dp_site_set "$line"
}

# dp_site_alias <service>  - its name in the tunnel's network (not after dp_site_use). An app
# name holds no dot, so this is never the name of another app. Without .internal, a site called
# "blog" would be app-shop.blog: when its container is away, Docker would ask the internet for it
dp_site_alias() { if [[ $1 == "$APP_SERVICE" ]]; then echo "app-$APP_NAME"; else echo "app-$APP_NAME.$1.internal"; fi; }

# _dp_rel_json <release>  - the repo's compose file as JSON; nothing when it has an error
_dp_rel_json() { docker compose --project-directory "$1" -f "$1/$APP_COMPOSE" config --format json 2>/dev/null; }

# dp_rel_labelled <release>  - its services with the label server-manager.frontend, one per line
dp_rel_labelled() {
    _dp_rel_json "$1" | jq -r '.services // {} | to_entries[] | select(.value.labels["server-manager.frontend"]?) | .key' 2>/dev/null
}

# dp_running_sites  - the labelled frontends of the version that runs, read from the tool's own
# override file (written for that version; quicker than asking docker compose)
dp_running_sites() { awk '/^  [^ ]/ {s = $1; sub(/:$/, "", s)} /FRONTEND_ACCESS:/ {print s}' "$(dp_app_dir "$APP_NAME")/compose.server.yml" 2>/dev/null; }

# dp_labelled  - the loaded app is one whose repo says which services are frontends
dp_labelled() { (( ${#APP_SITES[@]} )) || { [[ -n $(dp_current) ]] && [[ -n $(dp_rel_labelled "$(dp_rel_dir)/$(dp_current)") ]]; }; }

# dp_sites_sync <release> [its compose JSON]  - which services are frontends: those with the
# label server-manager.frontend: "<port><health path>". Saves port and path, and new ones with
# mode none. DP_SITES_HERE = the release's frontends, DP_SITES_LABELLED = those with the label,
# DP_SITES_NEW = just added, DP_SITES_GONE = saved but not in the release (nothing is removed
# here). 1 + DP_REASON on a bad label
dp_sites_sync() {
    local json=${2-} s label line loc
    DP_REASON="" DP_SITES_HERE=$APP_SERVICE DP_SITES_LABELLED="" DP_SITES_NEW="" DP_SITES_GONE=""
    (( $# > 1 )) || json=$(_dp_rel_json "$1")
    [[ -n $json ]] || return 0
    while IFS=$'\t' read -r s label; do
        [[ -n $s ]] || continue
        if ! dp_valid_label "$s"; then
            DP_REASON="service $s has the label server-manager.frontend: such a name must be small letters, digits and -, at most 31"; return 1
        fi
        if [[ $label != */* ]] || ! dp_valid_port "${label%%/*}" || ! dp_valid_path "/${label#*/}"; then
            DP_REASON="service $s: the label server-manager.frontend must be a port and a path, e.g. 8080/api/health"; return 1
        fi
        DP_SITES_LABELLED+=" $s"
        [[ $s == "$APP_SERVICE" ]] || DP_SITES_HERE+=" $s"
        line=$(dp_site_line "$s") || DP_SITES_NEW+="${DP_SITES_NEW:+ }$s"
        loc=$(cut -d'|' -f6 <<<"$line"); [[ -n $loc ]] || loc=$(dp_free_port 18000)
        [[ $line == "$s|${label%%/*}|"*"|$loc|/${label#*/}" ]] ||
            dp_app_edit _dp_site_label "$s" "${label%%/*}" "/${label#*/}" "$loc" || { DP_REASON="could not save the settings of $s"; return 1; }
    done < <(jq -r '.services // {} | to_entries[] | select(.value.labels["server-manager.frontend"]?) | [.key, .value.labels["server-manager.frontend"]] | @tsv' <<<"$json" 2>/dev/null)
    for line in "${APP_SITES[@]}"; do
        s=${line%%|*}; [[ " $DP_SITES_HERE " == *" $s "* ]] || DP_SITES_GONE+="${DP_SITES_GONE:+ }$s"
    done
    return 0
}

# _dp_site_label <service> <port> <health path> <local port>  - what the label says; a frontend
# not known yet gets mode none
_dp_site_label() {
    local line mode=none host="" ts=""
    line=$(dp_site_line "$1") && IFS='|' read -r _ _ mode host ts _ <<<"$line"
    dp_site_set "$1|$2|$mode|$host|$ts|$4|$3"
}

# dp_site_change_mode <app> <service> <mode> <host> <tailscale port>  - closes the old address,
# restarts the frontend so that its nginx knows the new mode, then opens the new address.
# 1 + DP_REASON: Cloudflare kept the old address (the mode stays), or it does not run (mode none)
dp_site_change_mode() {
    local why rc; why=$(mktemp)
    mkdir -p "$STATE_DIR"
    (
        if ! flock -w "${DP_MODE_LOCK_WAIT:-10}" 9; then DP_REASON="a deploy of $1 is running - try again when it is done"; false
        else _dp_site_change "$@"; fi
        rc=$?; printf '%s' "$DP_REASON" >"$why"; exit "$rc"
    ) 9>>"$STATE_DIR/deploy-$1.lock"
    rc=$?; DP_REASON=$(cat "$why"); rm -f "$why"
    return "$rc"
}

_dp_site_change() {
    local s=$2 old new closed port mode host ts loc path rel
    DP_REASON=""
    dp_app_load "$1" && old=$(dp_site_line "$s") || { DP_REASON="$1 has no frontend $s"; return 1; }
    IFS='|' read -r _ port mode host ts loc path <<<"$old"
    new="$s|$port|$3|$4|$5|$loc|$path" closed="$s|$port|none|||$loc|$path"
    dp_valid_site "$new" || { DP_REASON="not a valid mode or address"; return 1; }
    if [[ -z $(dp_current) ]]; then dp_app_edit dp_site_set "$new"; return; fi

    # a build that failed may have left images of a version that was never deployed
    rel="$(dp_rel_dir)/$(dp_current)"
    dp_build "$rel" || { DP_REASON="the running version could not be built again, so $s is still $mode"; return 1; }

    dp_app_edit dp_site_set "$closed" || { DP_REASON="could not save the settings"; return 1; }   # the routes are made from them
    if [[ $mode == public ]]; then
        if [[ $s == "$APP_SERVICE" ]]; then dp_quick_stop "$1"; else dp_quick_stop "$1" "$s"; fi
    fi
    if ! dp_offline "$mode" "$host" "$ts"; then
        closed=$DP_REASON
        dp_app_edit dp_site_set "$old"; dp_online
        DP_REASON="the old address could not be closed, so $s is still $mode: $closed"; return 1
    fi

    dp_site_set "$new"                                      # saved when it runs
    if ! { dp_write_override "$rel" && dp_ensure_networks && dp_up "$rel" && dp_health_wait "$rel"; }; then
        new=${DP_REASON:-docker compose up failed}
        dp_app_edit dp_site_set "$closed"
        dp_write_override "$rel" && dp_up "$rel"
        DP_REASON="$s did not start again as $3, so nobody can open it now: $new"; return 1
    fi
    dp_app_edit dp_site_set "$(dp_site_line "$s")" || { DP_REASON="could not save the settings"; return 1; }
    log "deploy: $1 $s mode $mode -> $3"
    dp_online
}
