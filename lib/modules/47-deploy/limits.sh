# shellcheck shell=bash
# =============================================================================
#  47-deploy/limits.sh - CPU and RAM limits of an app's services. Each is a line in
#  APP_LIMITS (APP_LIMIT= in app.conf), either value may be empty:
#      service|ram|cpu          e.g. backend|512m|0.5
# =============================================================================

dp_valid_ram() { [[ $1 =~ ^[1-9][0-9]{0,6}[mg]$ ]] && { [[ $1 == *g ]] || (( ${1%m} >= 6 )); }; }    # Docker's minimum is 6m
dp_valid_cpu() { [[ $1 =~ ^(0|[1-9][0-9]{0,2})(\.[0-9]{1,2})?$ && $1 =~ [1-9] ]]; }

# dp_limit_line <service>  - its line; 1 = no limit
dp_limit_line() {
    local l
    for l in "${APP_LIMITS[@]}"; do [[ ${l%%|*} == "$1" ]] && { echo "$l"; return 0; }; done
    return 1
}

# dp_limit_set <service> <ram or ""> <cpu or "">  - in memory only; both empty = no limit
dp_limit_set() {
    local i
    dp_valid_service "$1" && { [[ -z $2 ]] || dp_valid_ram "$2"; } && { [[ -z $3 ]] || dp_valid_cpu "$3"; } || return 1
    for i in "${!APP_LIMITS[@]}"; do
        [[ ${APP_LIMITS[$i]%%|*} == "$1" ]] || continue
        if [[ -n $2$3 ]]; then APP_LIMITS[$i]="$1|$2|$3"; else unset "APP_LIMITS[$i]"; APP_LIMITS=("${APP_LIMITS[@]}"); fi
        return 0
    done
    [[ -z $2$3 ]] || APP_LIMITS+=("$1|$2|$3")
}

# _dp_limit_load <line of app.conf>
_dp_limit_load() {
    local s ram cpu
    [[ $1 =~ ^[^|]+\|[^|]*\|[^|]*$ ]] || return 1
    IFS='|' read -r s ram cpu <<<"$1"
    dp_limit_set "$s" "$ram" "$cpu"
}

# _dp_cpu_fit <cpu>  - at most the server's cores: Docker refuses more
_dp_cpu_fit() { awk -v c="$1" -v n="$(cores)" 'BEGIN {print (c + 0 > n + 0) ? n : c}'; }

# _dp_ram_bytes <512m|2g>
_dp_ram_bytes() { if [[ $1 == *g ]]; then echo $(( ${1%g} * 1073741824 )); else echo $(( ${1%m} * 1048576 )); fi; }

# dp_limit_yaml <service>  - its lines for the override; nothing without a limit. Each value
# in both forms: compose refuses two different values, and the repo may use either form
dp_limit_yaml() {
    local line ram cpu
    line=$(dp_limit_line "$1") || return 0
    IFS='|' read -r _ ram cpu <<<"$line"
    [[ -z $ram ]] || printf '    mem_limit: %s\n    memswap_limit: %s\n' "$ram" "$ram"
    [[ -z $cpu ]] || { cpu=$(_dp_cpu_fit "$cpu"); echo "    cpus: $cpu"; }
    echo "    deploy: { resources: { limits: { ${ram:+memory: $ram}${ram:+${cpu:+, }}${cpu:+cpus: \"$cpu\"} } } }"
}

# dp_repo_limits <release>  - "service|ram bytes|ram+swap bytes|cpu" of each service, as the
# repo's compose file says; empty = not set
dp_repo_limits() {
    _dp_rel_json "$1" | jq -r '.services // {} | to_entries[] | .value as $v | ($v.deploy.resources.limits // {}) as $l |
        [.key, ($v.mem_limit // $l.memory // ""), ($v.memswap_limit // ""), ($v.cpus // $l.cpus // "")] | map(tostring) | join("|")' 2>/dev/null
}

# dp_limit_change <app> <service> <ram or ""> <cpu or "">  - counts at once, without a restart,
# and on every deploy. 1 + DP_REASON: nothing was changed
dp_limit_change() { dp_change_locked "$1" _dp_limit_change "$@"; }

_dp_limit_change() {
    local s=$2 ram=$3 cpu=$4 rel="" ids="" err args=() rram="" rswap="" rcpu="" has
    DP_REASON=""
    dp_app_load "$1" || { DP_REASON="there is no app $1"; return 1; }
    [[ -z $ram ]] || dp_valid_ram "$ram" || { DP_REASON="not a valid RAM limit: $ram"; return 1; }
    [[ -z $cpu ]] || _dp_cpu_ok "$cpu" || { DP_REASON="the CPU limit must be between 0.01 and $(cores), the cores of this server"; return 1; }
    if [[ -n $(dp_current) ]]; then
        rel="$(dp_rel_dir)/$(dp_current)"
        ids=$(docker ps -aq --filter "label=com.docker.compose.project=sm-$1" --filter "label=com.docker.compose.service=$s" 2>/dev/null | xargs)
    fi
    if [[ -n $ids ]]; then
        IFS='|' read -r _ rram rswap rcpu < <(dp_repo_limits "$rel" | awk -F'|' -v s="$s" '$1 == s')
        # shellcheck disable=SC2086
        has=$(docker inspect -f '{{.HostConfig.Memory}} {{.HostConfig.NanoCpus}}' $ids 2>/dev/null)
        # Docker ignores 0 ("no limit") on a container that runs: it gets the server's size instead
        if [[ -n $ram ]]; then args+=(--memory "$ram" --memory-swap "$ram")
        elif [[ $rram =~ ^[1-9][0-9]*$ ]]; then
            [[ $rswap =~ ^[1-9][0-9]*$ ]] || rswap=$(( rram * 2 ))                  # Docker's default
            args+=(--memory "$rram" --memory-swap "$rswap")
        elif grep -q '^[1-9]' <<<"$has"; then
            rram=$(( $(ram_kb) * 1024 )); args+=(--memory "$rram" --memory-swap $(( rram * 2 )))
        fi
        if [[ -n $cpu ]]; then args+=(--cpus "$cpu")
        elif [[ -n $rcpu && $rcpu != 0 ]]; then args+=(--cpus "$(_dp_cpu_fit "$rcpu")")
        elif grep -q ' [1-9]' <<<"$has"; then args+=(--cpus "$(cores)"); fi
        # shellcheck disable=SC2086
        if (( ${#args[@]} )) && ! err=$(docker update "${args[@]}" $ids 2>&1); then
            DP_REASON="Docker refused the limit: $(tail -n 2 <<<"$err" | cut -c1-300)"; return 1
        fi
    fi
    dp_app_edit dp_limit_set "$s" "$ram" "$cpu" || { DP_REASON="could not save the settings: the limit is gone after the next deploy"; return 1; }
    log "deploy: $1 $s limits: RAM ${ram:-none}, CPU ${cpu:-none}"
    [[ -z $rel ]] || dp_write_override "$rel" || log "deploy: $1: override not written: $DP_REASON"   # the next deploy does it
    DP_REASON=""
}

# --- the menu ---------------------------------------------------------------------------------
_dp_cpu_ok()     { dp_valid_cpu "$1" && [[ $(_dp_cpu_fit "$1") == "$1" ]]; }
_dp_ram_answer() { [[ $1 == none ]] || dp_valid_ram "${1,,}"; }
_dp_cpu_answer() { [[ $1 == none ]] || _dp_cpu_ok "$1"; }

# _dp_bytes <what docker stats says, e.g. 1.5GiB>
_dp_bytes() {
    awk -v v="$1" 'BEGIN { u = v; gsub(/[0-9.]/, "", u); b = (u ~ /i/) ? 1024 : 1000
        p = index("KMGT", toupper(substr(u, 1, 1))); if (u == "B" || u == "") p = 0
        printf "%.0f\n", (v + 0) * b ^ p }'
}

# dp_app_use  - "service|ram bytes|cpu %" of the loaded app's containers, now
dp_app_use() {
    local ct ids
    ct=$(docker ps --filter "label=com.docker.compose.project=sm-$APP_NAME" --format '{{.ID}}|{{.Label "com.docker.compose.service"}}' 2>/dev/null)
    [[ -n $ct ]] || return 0
    ids=$(cut -d'|' -f1 <<<"$ct" | xargs)
    # shellcheck disable=SC2086
    docker stats --no-stream --format '{{.ID}}|{{.MemUsage}}|{{.CPUPerc}}' $ids 2>/dev/null | while IFS='|' read -r id mem cpu; do
        echo "$(awk -F'|' -v i="$id" '$1 == i {print $2}' <<<"$ct")|$(_dp_bytes "${mem%% *}")|$cpu"
    done
}

# dp_limits_sum <app> <service>  - bytes of all saved RAM limits of all apps, without this service's
dp_limits_sum() {
    local a l s ram
    for a in $(dp_list_apps); do
        ( dp_app_load "$a"
          for l in "${APP_LIMITS[@]}"; do
              IFS='|' read -r s ram _ <<<"$l"
              [[ -z $ram || ( $a == "$1" && $s == "$2" ) ]] || _dp_ram_bytes "$ram"
          done )
    done | awk '{n += $1} END {printf "%.0f\n", n}'
}

# _dp_limit_text <service> <repo's limits> <use>  - its line in the menu
_dp_limit_text() {
    local ram="" cpu="" rram rcpu mem pct t=""
    IFS='|' read -r _ ram cpu < <(dp_limit_line "$1")
    IFS='|' read -r _ rram _ rcpu < <(awk -F'|' -v s="$1" '$1 == s' <<<"$2")
    IFS='|' read -r _ mem pct < <(awk -F'|' -v s="$1" '$1 == s' <<<"$3" | sort -t'|' -k2,2nr)
    if [[ -n $ram ]]; then t="RAM $ram"; elif [[ $rram =~ ^[1-9][0-9]*$ ]]; then t="RAM $(human_kb $(( rram / 1024 ))) (repo)"; fi
    if [[ -n $cpu ]]; then t+="${t:+, }CPU $cpu"; elif [[ -n $rcpu && $rcpu != 0 ]]; then t+="${t:+, }CPU $rcpu (repo)"; fi
    t=${t:-no limit}
    if ! grep -q "^$1|" <<<"$2"; then t+=", not in the running version"
    elif [[ -n $mem ]]; then t+=", uses $(human_kb $(( mem / 1024 ))), CPU $pct"
    else t+=", not running"; fi
    echo "$t"
}

# dp_limits_menu <app>
dp_limits_menu() {
    local app=$1 t="CPU and RAM limits" repo use s l ram cpu mem sum total warn v items
    while :; do
        dp_app_load "$app" || return 1
        [[ -n $(dp_current) ]] || { ui_msg "$t" "$app does not run yet. Limits can be set after the first deploy."; return 0; }
        ui_info "$t" "Asking Docker..."
        repo=$(dp_repo_limits "$(dp_rel_dir)/$(dp_current)")
        [[ -n $repo ]] || { ui_msg "$t" "Could not read $APP_COMPOSE of the running version."; return 1; }
        use=$(dp_app_use) items=()
        while IFS= read -r s; do
            items+=("$s" "$(_dp_limit_text "$s" "$repo" "$use")")
        done < <({ cut -d'|' -f1 <<<"$repo"; printf '%s\n' "${APP_LIMITS[@]%%|*}"; } | awk 'NF && !x[$0]++')
        total=$(( $(ram_kb) * 1024 ))
        s=$(ui_menu "$t" "Services of $app. This server: $(human_kb "$(ram_kb)") RAM, $(cores) CPU cores.
A limit counts at once and stays after a deploy. A service that needs
more RAM than its limit is stopped by the system." "${items[@]}") || return 0

        ram="" cpu=""; IFS='|' read -r _ ram cpu < <(dp_limit_line "$s")
        mem=$(awk -F'|' -v s="$s" '$1 == s && $2 > m {m = $2} END {printf "%.0f", m}' <<<"$use")
        items=(none "no limit set here")
        for v in 128m 256m 512m 1g 2g 4g 8g 16g 32g 64g; do
            l=$(_dp_ram_bytes "$v"); (( l <= total )) || continue
            if (( l < mem )); then items+=("$v" "less than it uses now")
            elif (( l * 2 < mem * 3 )); then items+=("$v" "tight - close to what it uses now")
            else items+=("$v" "of $(human_kb "$(ram_kb)")"); fi
        done
        ram=$(_dp_choose "RAM of $s" "RAM limit of $s, e.g. 512m or 2g. It uses $(human_kb $(( mem / 1024 ))) now" "${ram:-none}" _dp_ram_answer \
            "Write a whole number with m or g, e.g. 512m or 2g (at least 6m), or none." "${items[@]}") || continue
        items=(none "no limit set here")
        for v in 0.25 0.5 1 2 4 8 16 32; do [[ $(_dp_cpu_fit "$v") != "$v" ]] || items+=("$v" "of $(cores) cores"); done
        cpu=$(_dp_choose "CPU of $s" "CPU limit of $s in cores, e.g. 0.5 or 2" "${cpu:-none}" _dp_cpu_answer \
            "Write a number from 0.01 to $(cores) with at most 2 decimals, e.g. 0.5, or none." "${items[@]}") || continue
        ram=${ram,,}; [[ $ram != none ]] || ram=""; [[ $cpu != none ]] || cpu=""

        warn=""
        if [[ -n $ram ]]; then
            l=$(_dp_ram_bytes "$ram")
            (( l >= mem )) || warn="$s uses $(human_kb $(( mem / 1024 ))) now, more than $ram: the system will probably stop it at once."
            sum=$(( $(dp_limits_sum "$app" "$s") + l ))
            (( sum <= total )) || warn+="${warn:+$'\n\n'}All apps together may then use $(human_kb $(( sum / 1024 ))), this server has $(human_kb "$(ram_kb)")."
        fi
        [[ -z $warn ]] || ui_yesno "$t" "$warn"$'\n\n'"Set it anyway?" || continue
        dp_limit_change "$app" "$s" "$ram" "$cpu" || ui_msg "$t" "Nothing was changed for $s: $DP_REASON"
    done
}
