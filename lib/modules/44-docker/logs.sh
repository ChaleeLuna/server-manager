# shellcheck shell=bash
# =============================================================================
#  44-docker/logs.sh - a size limit for every container's log, set once in
#  Docker's daemon.json (kept otherwise as it was; put back when Docker will
#  not start with it)
# =============================================================================

DK_DAEMON_JSON=${DK_DAEMON_JSON:-/etc/docker/daemon.json}

# _dk_daemon_json  - daemon.json's content ("{}" when missing or blank); 1 when not a JSON object
_dk_daemon_json() {
    local j="{}"
    [[ -s $DK_DAEMON_JSON ]] && j=$(cat "$DK_DAEMON_JSON")
    [[ -z ${j//[[:space:]]/} ]] && j="{}"
    jq -e 'type == "object"' >/dev/null 2>&1 <<<"$j" || return 1
    printf '%s\n' "$j"
}

# dk_log_state  - "unlimited" or "<size> x <files>"
dk_log_state() {
    local j s f
    j=$(_dk_daemon_json 2>/dev/null) || { echo unlimited; return; }
    read -r s f < <(jq -r 'if (."log-driver" // "json-file") == "json-file" and ."log-opts"."max-size"
                           then "\(."log-opts"."max-size") \(."log-opts"."max-file" // "1")" else "" end' <<<"$j" 2>/dev/null)
    if [[ -n $s ]]; then echo "$s x $f"; else echo unlimited; fi
}

# _dk_wait_ready  - up to DK_WAIT seconds for Docker to answer
_dk_wait_ready() {
    local i
    for (( i = 0; i < ${DK_WAIT:-30}; i++ )); do docker_ready && return 0; sleep 1; done
    docker_ready
}

# dk_log_set <size> <files>  - 0 when set and Docker runs again; else 1 + DK_REASON
dk_log_set() {
    local size=$1 files=$2 j new tmp
    DK_REASON=""
    [[ $size =~ ^[1-9][0-9]*[kmg]$ ]] || { DK_REASON="size must look like 10m (k, m or g)"; return 1; }
    [[ $files =~ ^[0-9]+$ ]] && (( files >= 1 && files <= 20 )) || { DK_REASON="files must be 1-20"; return 1; }
    dp_need_jq || { DK_REASON="jq could not be installed"; return 1; }
    j=$(_dk_daemon_json) || { DK_REASON="$DK_DAEMON_JSON is not valid JSON - not changed. Fix it by hand first."; return 1; }
    new=$(jq --arg s "$size" --arg f "$files" \
        '."log-driver" = "json-file" | ."log-opts" = ((."log-opts" // {}) + {"max-size": $s, "max-file": $f})' <<<"$j") ||
        { DK_REASON="could not build the new settings"; return 1; }
    mkdir -p "$(dirname "$DK_DAEMON_JSON")"
    [[ -e $DK_DAEMON_JSON ]] && cp -p "$DK_DAEMON_JSON" "$DK_DAEMON_JSON.bak"
    tmp=$(mktemp "$DK_DAEMON_JSON.XXXXXX") || { DK_REASON="could not write $DK_DAEMON_JSON"; return 1; }
    printf '%s\n' "$new" >"$tmp" && chmod 644 "$tmp" && mv -f "$tmp" "$DK_DAEMON_JSON"
    systemctl restart docker >/dev/null 2>&1
    if _dk_wait_ready; then log "OK   docker log limit $size x $files"; return 0; fi
    # Docker did not come back with the new file: put the old one back
    if [[ -e $DK_DAEMON_JSON.bak ]]; then cp -p "$DK_DAEMON_JSON.bak" "$DK_DAEMON_JSON"; else rm -f "$DK_DAEMON_JSON"; fi
    systemctl restart docker >/dev/null 2>&1
    _dk_wait_ready
    log "FAIL docker log limit $size x $files - old daemon.json put back"
    DK_REASON="Docker did not start with the new setting, so the old daemon.json was put back. See why: journalctl -u docker -n 50"
    return 1
}

# dk_no_comeback  - running containers that stay stopped after a Docker restart (restart policy "no")
dk_no_comeback() {
    local ids n p
    ids=$(docker ps -q 2>/dev/null); [[ -n $ids ]] || return 0
    # shellcheck disable=SC2086
    docker inspect -f '{{.Name}}|{{.HostConfig.RestartPolicy.Name}}' $ids 2>/dev/null |
        while IFS='|' read -r n p; do [[ ${p:-no} == no ]] && echo "${n#/}"; done
}
