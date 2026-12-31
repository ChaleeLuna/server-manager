# shellcheck shell=bash
# =============================================================================
#  47-deploy/status.sh - is an app running? List apps and the page of one app
#  (the website shows the same states)
# =============================================================================

# dp_containers  - name state restarting exit oom health policy project service image, "|" between
dp_containers() {
    local ids; ids=$(docker ps -aq 2>/dev/null); [[ -n $ids ]] || return 0
    # shellcheck disable=SC2086
    docker inspect -f '{{.Name}}|{{.State.Status}}|{{.State.Restarting}}|{{.State.ExitCode}}|{{.State.OOMKilled}}|{{if .State.Health}}{{.State.Health.Status}}{{end}}|{{.HostConfig.RestartPolicy.Name}}|{{index .Config.Labels "com.docker.compose.project"}}|{{index .Config.Labels "com.docker.compose.service"}}|{{.Config.Image}}' $ids 2>/dev/null | sed 's#^/##; s/<no value>//g'
}

# dp_app_state <docker state> <containers>  - for the loaded app:
# up | starting | unhealthy | down | stopped | new | unknown
dp_app_state() {
    [[ $1 == ready || $1 == nocompose ]] || { echo unknown; return; }
    [[ -n $(dp_current) ]] || { echo new; return; }
    local n s re code oom health pol proj svc _img main="" bad="" st=up seen=" "
    while IFS='|' read -r n s re code oom health pol proj svc _img; do
        [[ $proj == "sm-$APP_NAME" ]] || continue
        seen+="$svc "
        if [[ -z $APP_SERVICE || $svc == "$APP_SERVICE" ]]; then
            if [[ $s == running ]]; then main=up
            elif [[ -z $main ]]; then docker_stopped_on_purpose "$n" && main=stopped; fi
        fi
        { [[ $re == true ]] || al_ct_down "$s" "$pol" "$n" "$oom" "$code"; } && bad=1
        [[ $health == unhealthy ]] && st=unhealthy
        [[ $health == starting && $st == up ]] && st=starting
    done <<<"$2"
    for svc in $(dp_running_sites); do [[ $seen == *" $svc "* ]] || bad=1; done
    if [[ $main == stopped ]]; then echo stopped
    elif [[ -n $bad || -z $main ]]; then echo down
    else echo "$st"; fi
}

dp_state_text() {
    case $1 in
        up)        echo "online" ;;
        starting)  echo "starting" ;;
        unhealthy) echo "UNHEALTHY" ;;
        down)      echo "DOWN" ;;
        stopped)   echo "stopped" ;;
        new)       echo "not deployed" ;;
        *)         echo "unknown" ;;
    esac
}

# _dp_last_deploy <app>  - "<date time> <TAB> <result> <TAB> <url or reason>" of the last one
_dp_last_deploy() { awk -F'\t' -v a="$1" '$2 == a {l = $1 "\t" $4 "\t" $5} END {if (l != "") print l}' "$DP_HISTORY" 2>/dev/null; }

# dp_status_text <app>  - everything about one app on one page
dp_status_text() {
    local st at res why n s re code oom health _pol proj svc _img any=""
    dp_app_load "$1" || return 1
    local cts; cts=$(dp_containers); st=$(dp_app_state "$(docker_state)" "$cts")
    echo "State      : $(dp_state_text "$st")"
    case $st in
        down|unhealthy) echo "             Why: Deploy > Logs > App logs" ;;
        stopped)        echo "             Stopped in Docker > Containers, start it there" ;;
        new)            echo "             Push to $APP_BRANCH to deploy it" ;;
        unknown)        echo "             Docker is not running, see: Docker" ;;
    esac
    if (( ${#APP_SITES[@]} )); then dp_urls | sed '1s/^/Address    : /; 1!s/^/             /'
    else echo "Address    : $(dp_url)"; fi
    echo "Repo       : $APP_REPO ($APP_BRANCH)"
    [[ $st == new ]] || echo "Version    : $(dp_rel_sha "$(dp_current)")"
    IFS=$'\t' read -r at res why < <(_dp_last_deploy "$1")
    echo "Last deploy: ${at:--}${res:+  $res}"
    [[ -n $res && $res != OK && -n $why ]] && echo "             $why"
    echo "Runner     : $(dp_runner_state "$1")"
    echo "Database   : ${APP_DB:-none}"
    echo ".env       : $(dp_env_list "$(dp_app_dir "$1")/.env" | grep -c .) variable(s)$(dp_env_waiting "$1" && echo ", changed since the last deploy")"
    echo; echo "CONTAINERS"
    while IFS='|' read -r n s re code oom health _pol proj svc _img; do
        [[ $proj == "sm-$1" ]] || continue
        any=1
        [[ $re == true ]] && s="keeps restarting"
        [[ $s == exited ]] && s="exited (code $code$([[ $oom == true ]] && echo ", out of memory"))"
        printf '  %-14s %s%s\n' "$svc" "$s" "${health:+, $health}"
    done <<<"$cts"
    [[ -n $any ]] || echo "  none"
}

dp_list_menu() {
    local a c st ds cts items up bad line at res t="List apps"
    while :; do
        [[ -n $(dp_list_apps) ]] || { ui_msg "$t" "There is no app yet. Use: Apps > Create app, or Add app."; return; }
        ds=$(docker_state); cts=$(dp_containers); items=() up=0 bad=0
        for a in $(dp_list_apps); do
            st=$( dp_app_load "$a" && dp_app_state "$ds" "$cts" )
            case $st in up) up=$(( up + 1 )) ;; down|unhealthy) bad=$(( bad + 1 )) ;; esac
            IFS=$'\t' read -r at res _ < <(_dp_last_deploy "$a") || at="" res=""
            printf -v line '%-16s %-13s %s' "$a" "$(dp_state_text "$st")" "$( dp_app_load "$a" && dp_modes )${at:+ · ${at:0:16} $res}"
            items+=("$a" "$line")
        done
        c=$(UI_NOTAGS=1 ui_menu "$t" "$(( ${#items[@]} / 2 )) app(s), $up online$( (( bad )) && echo ", $bad with a PROBLEM"). Choose one for details." "${items[@]}" @again "Refresh - look again") || return
        [[ $c == @again ]] || dp_status_text "$c" | ui_text "App: $c"
    done
}
