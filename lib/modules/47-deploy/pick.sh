# shellcheck shell=bash
# =============================================================================
#  47-deploy/pick.sh - the lists of Add app and Edit app: repos, branches and compose
#  files from GitHub, services and ports from the compose file, domains from Cloudflare
# =============================================================================

# _dp_choose <title> <text> <default> <check-function> <why> [value description]...
# asks until the answer passes the check; 1 on Cancel or an empty answer
_dp_choose() {
    local t=$1 text=$2 def=$3 check=$4 why=$5 a; shift 5
    while :; do
        a=$(choose "$t" "$text" "$def" "$text" "$@") || return 1
        [[ -n $a ]] || return 1
        if "$check" "$a"; then printf '%s' "$a"; return 0; fi
        ui_msg "$t" "$why"
    done
}

# _dp_gh_open <title> <what it lists> <function> [argument]...  - asks for the token and
# loads a list with it, again after an error; an empty answer leaves DP_GH_TOKEN empty
# (type everything), 1 = cancelled. DP_GH_TOKEN must be a local variable of the caller.
_dp_gh_open() {
    local t=$1 what=$2; shift 2
    DP_GH_TOKEN=""
    dp_need_jq || return 0
    while :; do
        DP_GH_TOKEN=$(ui_password "$t" "GitHub token, to choose $what from a list
(used now, never saved). The one for Create app works. A new one: GitHub /
Settings / Developer settings / Fine-grained tokens, all repositories,
  Contents: Read-only     Administration: Read and write (the runner)
Leave empty to type everything yourself.") || return 1
        [[ -n $DP_GH_TOKEN ]] || return 0
        if [[ ! $DP_GH_TOKEN =~ ^[A-Za-z0-9_]+$ ]]; then ui_msg "$t" "That does not look like a GitHub token."; continue; fi
        ui_info "$t" "Asking GitHub..."
        "$@" && return 0
        ui_msg "$t" "$DP_GH_ERROR"
    done
}

# _dp_gh_list_failed <title> <what>  - says why there is no list; the text box follows
_dp_gh_list_failed() { ui_msg "$1" "$2 could not be listed, so type it: $DP_GH_ERROR"; }

# _dp_repo_items [template]  - sets DP_ITEMS from DP_GH_REPOS; "template" = only repos made
# from our templates
_dp_repo_items() {
    local n vis day from
    DP_ITEMS=()
    while IFS=$'\t' read -r n vis day from; do
        [[ -n $n ]] && dp_valid_repo "$n" || continue
        [[ -z ${1:-} ]] || _dp_from_our_template "$from" || continue
        DP_ITEMS+=("$n" "$vis${day:+, last push $day}")
    done <<<"${DP_GH_REPOS:-}"
}

# _dp_line_items <lines> <description of the first> <check>  - DP_ITEMS, one per good line
_dp_line_items() {
    local l d=$2
    DP_ITEMS=()
    while IFS= read -r l; do [[ -n $l ]] && "$3" "$l" && { DP_ITEMS+=("$l" "$d"); d=""; }; done <<<"$1"
}

# ---- services and ports -----------------------------------------------------------------
# _dp_src_json <folder>  - DP_SRC = the compose file as JSON, variables left as they are
_dp_src_json() {
    DP_SRC=$(docker compose -p x --project-directory "$1" -f "$1/$APP_COMPOSE" config --no-interpolate --format json 2>/dev/null) &&
        jq -e '.services | type == "object"' >/dev/null 2>&1 <<<"$DP_SRC" || { DP_SRC=""; return 1; }
}

# _dp_src_ports <folder> <service> [gh]  - the ports the service listens on, one per line; "gh"
# = its Dockerfile is not in the folder yet, get it from GitHub
_dp_src_ports() {
    local dir=$1 s=$2 f
    {
        jq -r --arg s "$s" '.services[$s] | (.ports // [])[], (.expose // [])[]
            | if type == "object" then .target else (tostring | split(":") | last | split("/")[0]) end' <<<"$DP_SRC"
        # the address its own health check opens
        jq -r --arg s "$s" '.services[$s].healthcheck.test // "" | if type == "array" then join(" ") else . end
            | scan("(?:localhost|127[.]0[.]0[.]1|0[.]0[.]0[.]0):([0-9]+)")[0]' <<<"$DP_SRC"
        f=$(jq -r --arg s "$s" '.services[$s].build | select(type == "object" and .dockerfile_inline == null)
            | "\(.context // "")/\(.dockerfile // "Dockerfile")"' <<<"$DP_SRC")
        if [[ $f == "$dir"/* ]]; then
            f=${f#"$dir"/}; f=${f//\/.\//\/}; f=${f#./}
            if _dp_valid_compose "$f"; then
                [[ ${3:-} == gh ]] && dp_gh_file "$APP_REPO" "$APP_BRANCH" "$f" "$dir" 2>/dev/null
                [[ -f $dir/$f ]] && awk 'toupper($1) == "EXPOSE" {for (i = 2; i <= NF; i++) {sub(/\/.*/, "", $i); print $i}}' "$dir/$f"
            fi
        fi
    } 2>/dev/null | while IFS= read -r f; do dp_valid_port "$f" && echo "$f"; done | awk '!seen[$0]++'
}

# _dp_ask_service <title> <folder or ""> [gh]  - sets APP_SERVICE and APP_PORT; 1 = cancelled
_dp_ask_service() {
    local t=$1 dir=$2 s p svc port
    DP_ITEMS=() DP_SRC=""
    if [[ -n $dir ]] && _dp_src_json "$dir"; then
        while IFS=$'\t' read -r s p; do
            dp_valid_service "$s" && DP_ITEMS+=("$s" "$p")
        done < <(jq -r '.services | to_entries[] | [.key, (if .value.build then "built from the repo" else "image " + (.value.image // "-") end)] | @tsv' <<<"$DP_SRC")
    fi
    svc=$(_dp_choose "$t" "Service in $APP_COMPOSE that serves the website" "$APP_SERVICE" dp_valid_service "Not a service name." "${DP_ITEMS[@]}") || return 1
    port=""; [[ $svc == "$APP_SERVICE" ]] && port=$APP_PORT
    DP_ITEMS=()
    [[ -n $DP_SRC ]] && _dp_line_items "$(_dp_src_ports "$dir" "$svc" "${3:-}")" "" dp_valid_port
    port=$(_dp_choose "$t" "Port $svc listens on inside its container" "$port" dp_valid_port "Use a number 1-65535." "${DP_ITEMS[@]}") || return 1
    APP_SERVICE=$svc APP_PORT=$port
}

# ---- domain -------------------------------------------------------------------------------
# _dp_ask_zone  - prints the domain to use; nothing when Cloudflare gave no list; 1 = cancelled
_dp_ask_zone() {
    local id z items=()
    dp_cf_zones >/dev/null || return 0
    while read -r id z; do dp_valid_host "$z" && items+=("$z" ""); done <<<"$DP_CF_ZONES"
    case ${#items[@]} in
        0) ;;
        2) echo "${items[0]}" ;;
        *) z=""; [[ -n ${APP_HOST:-} ]] && for id in "${items[@]}"; do [[ -n $id && ( $APP_HOST == "$id" || $APP_HOST == *".$id" ) ]] && z=$id; done
           UI_DEFAULT=$z ui_menu "Hostname" "Domain for $APP_NAME" "${items[@]}" ;;
    esac
}

_dp_ask_host() {
    local a z def name=${DP_ASK_HOST:-$APP_NAME}
    z=$(_dp_ask_zone) || return 1
    def=${APP_HOST:-}
    if [[ -n $z ]]; then
        case $def in "$z") def=@ ;; *".$z") def=${def%".$z"} ;; *) def=$name ;; esac
    fi
    while :; do
        if [[ -n $z ]]; then
            a=$(ui_input "Hostname" "Name in front of $z, e.g. $name for $name.$z
(@ = $z itself)" "$def") || return 1
        else
            a=$(ui_input "Hostname" "Public address of ${DP_ASK_NAME:-$APP_NAME}, e.g. $name.yourdomain.com
(the domain must be in your Cloudflare account)" "$def") || return 1
        fi
        [[ -n $a ]] || return 1
        if [[ -n $z ]]; then case $a in @) a=$z ;; *.*) ;; *) a="$a.$z" ;; esac; fi      # a full name works too
        _dp_host_free "$a" && { printf '%s' "$a"; return 0; }
    done
}

# ---- frontends ------------------------------------------------------------------------------
# _dp_pick_site <title> [public]  - prints one frontend of the loaded app; asks only when
# there is a choice; 1 = none fits, or cancelled
_dp_pick_site() {
    local s mode items=()
    while IFS='|' read -r s _ mode _; do
        [[ -z ${2:-} || $mode == "$2" ]] && items+=("$s" "$mode")
    done < <(dp_site_list)
    case ${#items[@]} in
        0) return 1 ;;
        2) echo "${items[0]}" ;;
        *) ui_menu "$1" "Which frontend of $APP_NAME?" "${items[@]}" ;;
    esac
}
