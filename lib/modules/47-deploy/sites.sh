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
# name holds no dot, so this is never the name of another app
dp_site_alias() { if [[ $1 == "$APP_SERVICE" ]]; then echo "app-$APP_NAME"; else echo "app-$APP_NAME.$1"; fi; }

# _dp_rel_json <release>  - the repo's compose file as JSON; nothing when it has an error
_dp_rel_json() { docker compose --project-directory "$1" -f "$1/$APP_COMPOSE" config --format json 2>/dev/null; }

# dp_sites_sync <release> [its compose JSON]  - which services are frontends: those with the
# label server-manager.frontend: "<port><health path>". Saves port and path, and new ones with
# mode none. DP_SITES_HERE = the release's frontends, DP_SITES_LABELLED = those with the label,
# DP_SITES_NEW = just added, DP_SITES_GONE = saved but not in the release (nothing is removed
# here). 1 + DP_REASON on a bad label
dp_sites_sync() {
    local json=${2-} s label line mode host ts loc rest changed=""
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
        if line=$(dp_site_line "$s"); then IFS='|' read -r _ _ mode host ts loc _ <<<"$line"
        else mode=none host="" ts="" loc=""; DP_SITES_NEW+="${DP_SITES_NEW:+ }$s"; line=""; fi
        [[ -n $loc ]] || loc=$(dp_free_port 18000)
        rest="$s|${label%%/*}|$mode|$host|$ts|$loc|/${label#*/}"
        [[ $rest == "$line" ]] || { dp_site_set "$rest"; changed=1; }
    done < <(jq -r '.services // {} | to_entries[] | select(.value.labels["server-manager.frontend"]?) | [.key, .value.labels["server-manager.frontend"]] | @tsv' <<<"$json" 2>/dev/null)
    for line in "${APP_SITES[@]}"; do
        s=${line%%|*}; [[ " $DP_SITES_HERE " == *" $s "* ]] || DP_SITES_GONE+="${DP_SITES_GONE:+ }$s"
    done
    [[ -z $changed ]] || dp_app_save
}
