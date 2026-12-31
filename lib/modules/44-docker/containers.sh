# shellcheck shell=bash
# =============================================================================
#  44-docker/containers.sh - every container: list, who it belongs to, start /
#  stop / restart, logs, shell, details
# =============================================================================

# _dk_app_of <compose project>  - the Deploy app of project sm-<app>, when that app exists
_dk_app_of() {
    [[ $1 == sm-* ]] || return 1
    local a=${1#sm-}
    [[ -f $DP_APPS_DIR/$a/app.conf ]] || return 1
    echo "$a"
}

# dk_owner <name> <compose project>  - "Deploy: <app>", "Database", "Cloudflare", the
# project name, or nothing
dk_owner() {
    local a
    if a=$(_dk_app_of "$2"); then echo "Deploy: $a"
    elif [[ $1 == "$DB_CT" ]]; then echo "Database"
    elif [[ $1 == "$DP_CFD_CT" ]] || { [[ $1 == server-manager-quick-* ]] && [[ -f $DP_APPS_DIR/$(sed "s/^server-manager-quick-//; s/[.].*//" <<<"$1")/app.conf ]]; }; then
        echo "Cloudflare"
    else echo "$2"; fi
}

# dk_owned <name> <compose project>  - a container this tool runs (exact names only)
dk_owned() { local o; o=$(dk_owner "$1" "$2"); [[ $o == "Deploy: "* || $o == Database || $o == Cloudflare ]]; }

# _dk_host_ports <ports text>  - "8080,8443" (published host ports), or "-"
_dk_host_ports() {
    local p; p=$(grep -oE ':[0-9]+(-[0-9]+)?->' <<<"$1" | tr -d ':>' | sed 's/-$//' | sort -un | paste -sd, -)
    echo "${p:--}"
}

# _dk_stats_fresh  - DK_STATS = docker stats of running containers, asked again after
# 10 s at most or after a start / stop (it takes a second or two)
_dk_stats_fresh() {
    [[ -n ${DK_STATS_AT:-} ]] && (( SECONDS - DK_STATS_AT < 10 )) && return 0
    DK_STATS=$(docker stats --no-stream --format '{{.Name}}|{{.CPUPerc}}|{{.MemUsage}}' 2>/dev/null); DK_STATS_AT=$SECONDS
}

# dk_container_items  - (1 + the docker error when Docker does not answer) one container per line: "<name>\t<state> · <cpu> <ram> · <ports> · <owner>",
# running first, then by name
dk_container_items() {
    local list stats n st ports proj cpu mem own line
    list=$(docker ps -a --format '{{.Names}}|{{.State}}|{{.Ports}}|{{.Label "com.docker.compose.project"}}' 2>&1) ||
        { echo "$list"; return 1; }                # the docker error, for the caller to show
    [[ -n $list ]] || return 0
    grep -q '|running|' <<<"$list" && { _dk_stats_fresh; stats=$DK_STATS; }
    while IFS='|' read -r n st ports proj; do
        [[ -n $n ]] || continue
        cpu=- mem=-
        if [[ $st == running ]]; then
            IFS='|' read -r _ cpu mem < <(awk -F'|' -v n="$n" '$1 == n {print; exit}' <<<"$stats")
            cpu=${cpu:--}; mem=${mem%% /*}; mem=${mem:--}
        fi
        own=$(dk_owner "$n" "$proj")
        line="$st · $cpu $mem · $(_dk_host_ports "$ports")${own:+ · $own}"
        printf '%s|%s\t%s\n' "$([[ $st == running ]] && echo 0 || echo 1)" "$n" "$line"
    done <<<"$list" | sort -t'|' -k1,1 -k2 | cut -d'|' -f2-
}

# dk_containers  - picker, then the container's own menu
dk_containers() {
    local items=() n line c out
    while :; do
        items=()
        _dk_stats_fresh                             # here, so the subshell below finds it cached
        out=$(dk_container_items) || { ui_msg "Containers" "Could not ask Docker:
$out"; return; }
        while IFS=$'\t' read -r n line; do [[ -n $n ]] && items+=("$n" "$line"); done <<<"$out"
        (( ${#items[@]} )) || { ui_msg "Containers" "No containers yet."; return; }
        c=$(ui_menu "Containers" "$(( ${#items[@]} / 2 )) container(s) - pick one" "${items[@]}") || return
        dk_container_menu "$c"
    done
}

# _dk_effect <name> <project>  - what goes down when this tool's container stops
_dk_effect() {
    local a
    if a=$(_dk_app_of "$2"); then echo "$a's website goes down until you start it or deploy again. (Deploy > Apps)"
    else case $(dk_owner "$1" "$2") in
        Database)   echo "Apps that use the database stop working. (Database > Stop)" ;;
        Cloudflare) echo "Public apps go offline." ;;
    esac; fi
}

# _dk_mask <project>  - hides a Deploy app's .env values; others pass through
_dk_mask() { local a; if a=$(_dk_app_of "$1"); then dp_mask "$a"; else cat; fi; }

# _dk_do <verb> <name>  - docker start|stop|restart; shows the docker error on failure
_dk_do() {
    local out
    if out=$(docker "$1" "$2" 2>&1); then
        log "OK   docker $1 $2"
        if [[ $1 == stop ]]; then docker_mark_stopped "$2"; else docker_unmark_stopped "$2"; fi
        return 0
    fi
    log "FAIL docker $1 $2 :: $out"
    ui_msg "Container: $2" "Could not $1 $2:
$out"
    return 1
}

dk_container_menu() {
    local n=$1 info st proj own items c
    while :; do
        info=$(docker inspect -f '{{.State.Status}}|{{index .Config.Labels "com.docker.compose.project"}}' "$n" 2>&1) ||
            { ui_msg "Container: $n" "Could not read $n:
$info"; return 1; }
        IFS='|' read -r st proj <<<"$info"
        own=$(dk_owner "$n" "$proj")
        items=()
        if [[ $st == running ]]; then items+=(
            stop    "Stop - stop the container"
            restart "Restart - stop and start it again")
        else items+=(
            start   "Start - start the container"); fi
        items+=(
            logs    "Logs - last 200 lines"
            follow  "Follow logs - live, Ctrl+C to go back")
        [[ $st == running ]] && items+=(
            shell   "Shell - a command line inside it")
        items+=(
            details "Details - image, ports, networks, mounts (only shows)")
        c=$(UI_NOTAGS=1 ui_menu "Container: $n" "$st${own:+ · $own}" "${items[@]}") || return
        case $c in
            start)  _dk_do start "$n"; DK_STATS_AT="" ;;
            stop|restart)
                if dk_owned "$n" "$proj"; then
                    ui_yesno "Container: $n" "${c^} $n? $(_dk_effect "$n" "$proj")" || continue
                fi
                _dk_do "$c" "$n"; DK_STATS_AT="" ;;
            logs)   docker logs --tail 200 -t "$n" 2>&1 | _dk_mask "$proj" | ui_text "Logs of $n" ;;
            follow) [[ $UI != plain ]] && clear
                    echo "==== Logs of $n - Ctrl+C to go back ===="
                    trap : INT
                    docker logs -f --tail 50 "$n" 2>&1 | _dk_mask "$proj"
                    trap - INT ;;
            shell)  [[ $UI != plain ]] && clear
                    echo "==== Shell in $n - type exit to go back ===="
                    docker exec -it "$n" sh -c 'command -v bash >/dev/null && exec bash || exec sh' ;;
            details) docker inspect -f 'Image:    {{.Config.Image}}
Created:  {{.Created}}
Restart:  {{.HostConfig.RestartPolicy.Name}}
Ports:    {{range $p, $b := .NetworkSettings.Ports}}{{$p}}{{range $b}} <- {{.HostIp}}:{{.HostPort}}{{end}}  {{end}}
Networks: {{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}
Mounts:{{range .Mounts}}
  {{.Type}} {{if .Name}}{{.Name}}{{else}}{{.Source}}{{end}} -> {{.Destination}}{{end}}' "$n" 2>&1 | ui_text "Details of $n" ;;
        esac
    done
}
