# shellcheck shell=bash
# =============================================================================
#  47-deploy/release.sh - the runner's checkout, release folders, build, start
#  and the health check
# =============================================================================

# dp_workspace  - where the app's runner checks the repo out
dp_workspace() { local r=${APP_REPO#*/}; printf '%s/%s/_work/%s/%s' "$DP_RUNNER_DIR" "$APP_NAME" "$r" "$r"; }

# dp_git <dir> args...  - git on the runner's checkout. Repo hooks and fsmonitor never run;
# as root it runs as the runner user (the checkout is that user's), when it exists
dp_git() {
    local d=$1; shift
    if (( EUID == 0 )) && getent passwd "$DP_RUNNER_USER" >/dev/null 2>&1; then
        runuser -u "$DP_RUNNER_USER" -- git -c core.hooksPath=/dev/null -c core.fsmonitor= -C "$d" "$@"
    else
        git -c safe.directory='*' -c core.hooksPath=/dev/null -c core.fsmonitor= -C "$d" "$@"
    fi
}

# dp_on_branch <ws>  - the checked-out commit is on origin/<APP_BRANCH>
dp_on_branch() {
    dp_git "$1" branch -r --contains HEAD 2>/dev/null | sed 's/^[ *]*//; s/ .*$//' | grep -qxF "origin/$APP_BRANCH"
}

dp_rel_dir()  { printf '%s/%s/releases' "$DP_SRV" "$APP_NAME"; }
dp_releases() { ls -1 "$(dp_rel_dir)" 2>/dev/null | sort -r; }
dp_current()  { local l; l=$(readlink "$DP_SRV/$APP_NAME/current" 2>/dev/null) && basename "$l"; }
dp_set_current() { ln -sfn "$1" "$DP_SRV/$APP_NAME/current"; }
dp_rel_sha()  { printf '%s' "${1##*-}"; }

# dp_write_override <release>  - compose.server.yml for that release's services;
# 1 + DP_REASON when a frontend's label is wrong
dp_write_override() {
    local svcs d json; d=$(dp_app_dir "$APP_NAME")
    json=$(_dp_rel_json "$1")
    dp_sites_sync "$1" "$json" || return 1
    svcs=$(dp_services "$1")
    DP_NONET=$(jq -r '.services | to_entries[] | select(.value.network_mode != null) | .key' 2>/dev/null <<<"$json" | paste -sd" " -)
    grep -qxF "$APP_SERVICE" <<<"$svcs" || svcs=$(printf '%s\n%s' "$APP_SERVICE" "$svcs")
    mkdir -p "$d"
    # shellcheck disable=SC2086
    dp_override_text $svcs >"$d/compose.server.yml"
}

# dp_release_new <ws> <sha>  - the files of commit <sha> (not the working tree: nothing a
# build step left behind) + .env, completed from the commit's .env.example; prints the folder
dp_release_new() {
    local ws=$1 sha=$2 rel env real base tmp
    # the checkout belongs to the runner user: no part of its path may be a link elsewhere
    local r=${APP_REPO#*/} w="$DP_RUNNER_DIR/$APP_NAME/_work"
    base="$(readlink -f "$DP_RUNNER_DIR")/$APP_NAME/_work/$r/$r"
    real=$(readlink -f "$ws" 2>/dev/null)
    if [[ -L $w || -L $w/$r || -L $ws || ! -d $ws || $real != "$base" ]]; then echo "the checkout folder is not inside $DP_RUNNER_DIR/$APP_NAME/_work" >&2; return 1; fi
    [[ $sha =~ ^[0-9a-f]{7,40}$ ]] || { echo "not a commit id: $sha" >&2; return 1; }
    rel="$(dp_rel_dir)/$(date -u +%Y%m%d-%H%M%S)-${sha:0:7}"
    mkdir -p "$rel" && chmod 755 "$rel" || return 1
    dp_git "$real" archive --format=tar "$sha" | tar -C "$rel" --no-same-owner --no-overwrite-dir -xf -
    local st=("${PIPESTATUS[@]}")
    (( st[0] == 0 && st[1] == 0 )) || { echo "could not copy commit ${sha:0:7} out of the checkout" >&2; rm -rf -- "$rel"; return 1; }
    chmod 755 "$rel"                                  # never the checkout's own mode
    env="$(dp_app_dir "$APP_NAME")/.env"
    dp_env_sync "$rel/.env.example" "$env" || { echo "could not add the new variables to .env: is the disk full?" >&2; rm -rf -- "$rel"; return 1; }
    tmp=$(mktemp "$(dp_rel_dir)/.env.XXXXXX") || return 1    # written aside, then renamed over
    if [[ -f $env ]]; then cat "$env" >"$tmp"; fi       # whatever the checkout put at .env
    chmod 600 "$tmp"; mv -f "$tmp" "$rel/.env"
    echo "$rel"
}

# dp_trim_releases <keep_also>  - newest DP_KEEP + current + <keep_also> stay
dp_trim_releases() {
    local cur keep=$1 n=0 r
    cur=$(dp_current)
    while read -r r; do
        [[ -n $r ]] || continue
        n=$(( n + 1 ))
        (( n <= DP_KEEP )) && continue
        [[ $r == "$cur" || $r == "$keep" ]] && continue
        rm -rf -- "$(dp_rel_dir)/${r:?}"
    done < <(dp_releases)
}

# dp_build <release>  - 0, the build's exit code, or 124 after DP_BUILD_TIMEOUT s
dp_build() {
    local pid end rc
    dp_compose "$1" build &
    pid=$!
    end=$(( SECONDS + DP_BUILD_TIMEOUT ))
    while kill -0 "$pid" 2>/dev/null; do
        if (( SECONDS >= end )); then
            pkill -TERM -P "$pid" 2>/dev/null; kill -TERM "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
            echo "build stopped after $DP_BUILD_TIMEOUT s"; return 124
        fi
        sleep "${DP_POLL:-3}"; (( DP_POLL )) || sleep 0.1
    done
    wait "$pid"; rc=$?
    return $rc
}

# dp_up <release dir>  - start the app; its containers count as running on purpose again
dp_up() {
    dp_compose "$1" up -d --remove-orphans || return
    local names; names=$(dp_compose "$1" ps -a --format "{{.Name}}" 2>/dev/null)
    # shellcheck disable=SC2086
    docker_unmark_stopped $names
    return 0
}

# dp_http_ok  - every frontend of the release answers; else DP_REASON + DP_BAD_SERVICE
dp_http_ok() {
    local code s loc path
    while IFS='|' read -r s _ _ _ _ loc path; do
        _dp_here "$s" || continue
        code=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "http://127.0.0.1:$loc$path" 2>/dev/null </dev/null)
        [[ $code =~ ^[0-9]{3}$ ]] && (( code >= 200 && code < 500 )) && continue
        DP_REASON="no answer on port $loc$path" DP_BAD_SERVICE=$s; return 1
    done < <(dp_site_list)
}

# dp_health_wait <release>  - every container running (healthy when it has a check)
# or done with exit 0, then the port of each frontend answers; DP_WAIT seconds in all.
# 1 + DP_REASON (+ DP_BAD_SERVICE) otherwise.
dp_health_wait() {
    local end=$(( SECONDS + DP_WAIT )) lines s state status code ready slow
    DP_REASON="" DP_BAD_SERVICE=""
    while :; do
        ready=1 slow=""
        lines=$(docker ps -a --filter "label=com.docker.compose.project=sm-$APP_NAME" \
                --format '{{.Label "com.docker.compose.service"}}|{{.State}}|{{.Status}}' 2>/dev/null)
        [[ -n $lines ]] || ready=""
        while IFS='|' read -r s state status; do
            [[ -n $s ]] || continue
            if [[ $state == exited || $state == dead ]]; then
                code=$(sed -nE 's/.*Exited \(([0-9]+)\).*/\1/p' <<<"$status")
                if [[ $code != 0 ]]; then DP_REASON="service $s exited (code ${code:-?})"; DP_BAD_SERVICE=$s; return 1; fi
            elif [[ $state == restarting ]]; then
                DP_REASON="service $s keeps restarting"; DP_BAD_SERVICE=$s; return 1
            elif [[ $status == *"(unhealthy)"* ]]; then
                DP_REASON="service $s is unhealthy"; DP_BAD_SERVICE=$s; return 1
            elif [[ $state != running || $status == *"health: starting"* ]]; then
                ready="" slow=$s
            fi
        done <<<"$lines"
        if [[ -n $ready ]] && ! _dp_restarted; then return 1; fi
        if [[ -n $ready ]] && dp_http_ok; then DP_REASON="" DP_BAD_SERVICE=""; return 0; fi
        if (( SECONDS >= end )); then
            if [[ -z $ready ]]; then DP_REASON="not ready after $DP_WAIT s"; DP_BAD_SERVICE=$slow; fi
            return 1
        fi
        sleep "${DP_POLL:-3}"; (( DP_POLL )) || sleep 0.1
    done
}

# _dp_restarted  - 0 = no container restarted since it was started; else DP_REASON
_dp_restarted() {
    local ids s n
    ids=$(docker ps -aq --filter "label=com.docker.compose.project=sm-$APP_NAME" 2>/dev/null)
    [[ -n $ids ]] || return 0
    while read -r s n; do
        if [[ $n =~ ^[0-9]+$ ]] && (( n > 0 )); then DP_REASON="service $s keeps restarting"; DP_BAD_SERVICE=$s; return 1; fi
    done < <(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}} {{.RestartCount}}' $ids 2>/dev/null)
    return 0
}

# dp_service_logs <release> [service]  - without a service: of all of them
dp_service_logs() { dp_compose "$1" logs --no-color --tail 200 ${2:+"$2"} 2>&1; }
