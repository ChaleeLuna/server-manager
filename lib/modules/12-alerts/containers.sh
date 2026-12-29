# shellcheck shell=bash
# =============================================================================
#  12-alerts/containers.sh - container alerts (Alerts > Choose alerts > Containers)
#    down       exited/dead, should restart (always / unless-stopped / on-failure),
#               not stopped on purpose, and a crash (exit not 0/143/137) or OOM kill
#    loop       restart count up 3+ within 10 min, or "restarting" two passes in a row
#    unhealthy  its healthcheck fails
#    missing    this tool's own PostgreSQL / cloudflared container is gone
#  While Docker does not answer, open container alerts stay open (no false
#  "resolved") and one "Docker is not running" problem is raised instead.
# =============================================================================

AL_CT_WINDOW=600            # seconds: restart counts within 10 minutes
AL_CT_LOOP=3                # restarts in that window = a crash loop

# al_docker_needed  - 0 when something here runs in Docker (Database, Cloudflare, apps)
al_docker_needed() {
    { declare -F db_installed >/dev/null && db_installed; } && return 0
    { declare -F dp_cf_ready >/dev/null && dp_cf_ready 2>/dev/null; } && return 0
    declare -F dp_list_apps >/dev/null && [[ -n $(dp_list_apps 2>/dev/null) ]]
}

# al_ct_problem_count  - container problems open right now
al_ct_problem_count() { find "$AL_STATE/active" -type f -name 'ct-*' 2>/dev/null | wc -l; }

# keep every open container alert open (Docker could not be asked this pass)
_al_ct_keep_open() {
    local f
    for f in "$AL_STATE"/active/ct-*; do [[ -f $f ]] && AL_SEEN+=("${f##*/}"); done
}

_al_ct_docker_down() {
    _al_ct_keep_open
    al_docker_needed && alert_problem docker-down "Docker is not running - containers are not checked. See: Docker > Start Docker."
    return 0
}

# _al_ct_restarts <safe name> <count>  - prints the restarts within the window
_al_ct_restarts() {
    local f="$AL_STATE/ct-restarts/$1" n=$2 now e c first="" bad=0
    now=$(date +%s)
    mkdir -p "$AL_STATE/ct-restarts"
    if [[ -f $f ]]; then
        while read -r e c; do (( c > n )) && bad=1; done <"$f"
        (( bad )) && : >"$f"                        # re-created container: start over
        awk -v t=$(( now - AL_CT_WINDOW )) '$1 >= t' "$f" >"$f.tmp"; mv -f "$f.tmp" "$f"
    fi
    echo "$now $n" >>"$f"
    read -r _ first <"$f"
    echo $(( n - first ))
}

# al_ct_down <state> <restart policy> <name> <oom killed> <exit code>  - 0 when it should
# run and does not: a crash, not stopped on purpose (the website uses the same rule)
al_ct_down() {
    [[ $1 == exited || $1 == dead ]] && [[ $2 == always || $2 == unless-stopped || $2 == on-failure ]] &&
        ! docker_stopped_on_purpose "$3" &&
        { [[ $4 == true ]] || [[ $5 != 0 && $5 != 143 && $5 != 137 ]]; }
}

al_containers_check() {
    _dk_have_cmd || return 0                        # no Docker here: nothing to watch
    docker_ready || { _al_ct_docker_down; return 0; }
    local ids out names=" " line n st restarting code oom health count policy safe k f
    ids=$(docker ps -a -q 2>/dev/null) || { _al_ct_docker_down; return 0; }
    if [[ -n $ids ]]; then
        # inspect fails when one container went away after ps; then the rest is still
        # printed: use it, keep the open alerts, and say "Docker down" only when it is
        # shellcheck disable=SC2086
        if ! out=$(docker inspect -f '{{.Name}}|{{.State.Status}}|{{.State.Restarting}}|{{.State.ExitCode}}|{{.State.OOMKilled}}|{{if .State.Health}}{{.State.Health.Status}}{{end}}|{{.RestartCount}}|{{.HostConfig.RestartPolicy.Name}}' $ids 2>/dev/null); then
            docker_ready || { _al_ct_docker_down; return 0; }
            _al_ct_keep_open
        fi
    fi
    while IFS='|' read -r n st restarting code oom health count policy; do
        n=${n#/}
        [[ -n $n ]] || continue
        names+="$n "
        safe=$(_al_safe "$n")
        [[ $count =~ ^[0-9]+$ ]] || count=0
        k=$(_al_ct_restarts "$safe" "$count")
        f="$AL_STATE/ct-restarting/$safe"
        if [[ $restarting == true ]]; then
            if [[ -f $f ]]; then
                alert_problem "ct-loop-$n" "Container $n keeps restarting ($k restarts in 10 min). See: Docker > Containers."
            else
                mkdir -p "${f%/*}"; : >"$f"
                (( k >= AL_CT_LOOP )) && alert_problem "ct-loop-$n" "Container $n keeps restarting ($k restarts in 10 min). See: Docker > Containers."
            fi
        else
            rm -f "$f"
            (( k >= AL_CT_LOOP )) && alert_problem "ct-loop-$n" "Container $n keeps restarting ($k restarts in 10 min). See: Docker > Containers."
        fi
        [[ $health == unhealthy ]] &&
            alert_problem "ct-health-$n" "Container $n is unhealthy (its healthcheck fails). See: Docker > Containers."
        if al_ct_down "$st" "$policy" "$n" "$oom" "$code"; then
            alert_problem "ct-down-$n" "Container $n is down (exit $code$([[ $oom == true ]] && echo ", out of memory")). See: Docker > Containers."
        fi
    done <<<"$out"

    if declare -F db_installed >/dev/null && db_installed && [[ $names != *" $DB_CT "* ]]; then
        alert_problem "ct-down-$DB_CT" "Container $DB_CT is missing. Start it: Database > Start."
    fi
    if declare -F dp_cf_ready >/dev/null && dp_cf_ready 2>/dev/null && [[ $names != *" $DP_CFD_CT "* ]]; then
        alert_problem "ct-down-$DP_CFD_CT" "Container $DP_CFD_CT is missing. Start it: Deploy > Cloudflare."
    fi
    return 0
}
