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

# dk_log_driver  - the log driver daemon.json sets ("json-file" when none)
dk_log_driver() {
    local j; j=$(_dk_daemon_json 2>/dev/null) || { echo json-file; return; }
    jq -r '."log-driver" // "json-file"' <<<"$j" 2>/dev/null || echo json-file
}

# dk_log_state  - "unlimited", "<size> x <files>" or "<driver> driver"
dk_log_state() {
    local j s f d
    j=$(_dk_daemon_json 2>/dev/null) || { echo unlimited; return; }
    d=$(jq -r '."log-driver" // "json-file"' <<<"$j" 2>/dev/null)
    case ${d:-json-file} in
        json-file) ;;
        local) echo "local driver (has its own limit)"; return ;;
        *) echo "$d driver"; return ;;
    esac
    read -r s f < <(jq -r 'if ."log-opts"."max-size"
                           then "\(."log-opts"."max-size") \(."log-opts"."max-file" // "1")" else "" end' <<<"$j" 2>/dev/null)
    if [[ -n $s ]]; then echo "$s x $f"; else echo unlimited; fi
}

# _dk_wait_ready  - up to DK_WAIT seconds for Docker to answer
_dk_wait_ready() {
    local i
    for (( i = 0; i < ${DK_WAIT:-30}; i++ )); do docker_ready && return 0; sleep 1; done
    docker_ready
}

# _dk_put_back  - the old daemon.json back (or none, when there was none)
_dk_put_back() {
    if [[ -e $DK_DAEMON_JSON.bak ]]; then cp -p "$DK_DAEMON_JSON.bak" "$DK_DAEMON_JSON"; else rm -f "$DK_DAEMON_JSON"; fi
}

# dk_log_set <size> <files>  - 0 when set and Docker runs again; else 1 + DK_REASON
dk_log_set() {
    local size=$1 files=$2 j new tmp had=0
    DK_REASON=""
    [[ $size =~ ^[1-9][0-9]*[kmg]$ ]] || { DK_REASON="size must look like 10m (k, m or g)"; return 1; }
    [[ $files =~ ^[0-9]+$ ]] && (( files >= 1 && files <= 20 )) || { DK_REASON="files must be 1-20"; return 1; }
    systemctl cat docker.service >/dev/null 2>&1 ||
        { DK_REASON="no docker.service on this server (Docker not run by systemd) - not changed"; return 1; }
    dp_need_jq || { DK_REASON="jq could not be installed"; return 1; }
    j=$(_dk_daemon_json) || { DK_REASON="$DK_DAEMON_JSON is not valid JSON - not changed. Fix it by hand first."; return 1; }
    # another driver's options mean nothing to json-file (and stop Docker from starting): drop them
    new=$(jq --arg s "$size" --arg f "$files" \
        'if (."log-driver" // "json-file") == "json-file"
         then ."log-opts" = ((."log-opts" // {}) + {"max-size": $s, "max-file": $f})
         else ."log-opts" = {"max-size": $s, "max-file": $f} end | ."log-driver" = "json-file"' <<<"$j") ||
        { DK_REASON="could not build the new settings"; return 1; }
    mkdir -p "$(dirname "$DK_DAEMON_JSON")" || { DK_REASON="could not write $DK_DAEMON_JSON - not changed"; return 1; }
    if [[ -e $DK_DAEMON_JSON ]]; then
        had=1
        cp -p "$DK_DAEMON_JSON" "$DK_DAEMON_JSON.bak" ||
            { DK_REASON="could not make a backup of $DK_DAEMON_JSON (disk full?) - not changed"; return 1; }
    else
        rm -f "$DK_DAEMON_JSON.bak"
    fi
    tmp=$(mktemp "$DK_DAEMON_JSON.XXXXXX") || { DK_REASON="could not write $DK_DAEMON_JSON (disk full?) - not changed"; return 1; }
    if ! { printf '%s\n' "$new" >"$tmp" && chmod 644 "$tmp" && mv -f "$tmp" "$DK_DAEMON_JSON"; }; then
        rm -f "$tmp"
        DK_REASON="could not write $DK_DAEMON_JSON (disk full?) - not changed"; return 1
    fi
    if ! systemctl restart docker >/dev/null 2>&1; then
        _dk_put_back
        systemctl reset-failed docker.service docker.socket >/dev/null 2>&1
        systemctl restart docker >/dev/null 2>&1
        log "FAIL docker log limit $size x $files - restart failed, old daemon.json put back"
        DK_REASON="could not restart Docker, so the old daemon.json was put back. See why: journalctl -u docker -n 50"
        _dk_wait_ready || DK_REASON+=" Docker is STILL DOWN. Start it: systemctl start docker"
        return 1
    fi
    if _dk_wait_ready; then log "OK   docker log limit $size x $files"; return 0; fi
    # Docker did not come back with the new file: put the old one back. The failed starts
    # count toward systemd's start limit, so clear it or the next restart is refused.
    _dk_put_back
    systemctl reset-failed docker.service docker.socket >/dev/null 2>&1
    systemctl restart docker >/dev/null 2>&1
    if _dk_wait_ready; then
        log "FAIL docker log limit $size x $files - old daemon.json put back"
        DK_REASON="Docker did not start with the new setting, so the old daemon.json was put back. See why: journalctl -u docker -n 50"
    else
        log "FAIL docker log limit $size x $files - old daemon.json put back, Docker still down"
        DK_REASON="Docker did not start with the new setting. The old daemon.json was put back, but Docker is STILL DOWN. Start it: systemctl start docker; see why: journalctl -u docker -n 50"
    fi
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

# dk_unlimited  - running json-file containers whose log has no size limit (other drivers keep
# their logs elsewhere and are left out)
dk_unlimited() {
    local ids n t c
    ids=$(docker ps -q 2>/dev/null); [[ -n $ids ]] || return 0
    # shellcheck disable=SC2086
    docker inspect -f '{{.Name}}|{{.HostConfig.LogConfig.Type}}|{{.HostConfig.LogConfig.Config}}' $ids 2>/dev/null |
        while IFS='|' read -r n t c; do [[ $t == json-file && $c != *max-size* ]] && echo "${n#/}"; done; return 0
}

# dk_recreate_ours  - recreates Database, Deploy apps (current release) and cloudflared so
# they pick up the log limit; one "ok"/"FAILED" line each
dk_recreate_ours() {
    local out a
    out=$(
        if db_installed; then
            if db_compose up -d --force-recreate >/dev/null 2>&1 && db_wait_healthy; then echo "ok      Database"
            else echo "FAILED  Database - see: docker logs $DB_CT"; fi
        fi
        for a in $(dp_list_apps); do
            ( dp_app_load "$a" || exit 0
              cur=$(dp_current); [[ -n $cur ]] || exit 0
              if dp_compose "$(dp_rel_dir)/$cur" up -d --force-recreate --remove-orphans >/dev/null 2>&1; then echo "ok      Deploy: $a"
              else echo "FAILED  Deploy: $a - see: Deploy > Logs"; fi )
        done
        if dp_cf_ready 2>/dev/null && [[ -f $DP_CFD_DIR/compose.yml ]]; then
            if dp_cfd_compose up -d --force-recreate >/dev/null 2>&1; then echo "ok      Cloudflare tunnel"
            else echo "FAILED  Cloudflare tunnel - see: docker logs $DP_CFD_CT"; fi
        fi
    )
    if [[ -z $out ]]; then echo "Nothing to recreate - this tool runs no containers on this server yet."
    else echo "$out"; log "docker: recreated this tool's containers for the log limit"; fi
}

_dk_after_text() {
    local u; u=$(dk_unlimited)
    echo "Limit set: $(dk_log_state)."
    echo
    echo "New limits apply only to containers created from now on. Deploy apps get it on their next deploy; the others with: Docker > Log limits > Apply now, or by recreating them."
    if [[ -n $u ]]; then echo; echo "Still without a limit:"; sed 's/^/  /' <<<"$u"; fi
}

dk_logs_menu() {
    local c size files nc drv
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "Log limits" "Now: $(dk_log_state). Without a limit a container's log grows until the disk is full." \
            set   "Set limit - size per file and number of files" \
            list  "Containers without a limit (only shows)" \
            apply "Apply now - recreate this tool's containers") || return
        case $c in
            set)
                size=$(choose_num "Log limits" "Size of one log file (k, m or g), e.g. 10m:" 10m "per file" 5m 10m 20m 50m 100m) || continue
                files=$(choose_num "Log limits" "How many log files to keep per container (1-20):" 3 files 1 2 3 5 10) || continue
                nc=$(dk_no_comeback | paste -sd' ' -)
                drv=$(dk_log_driver); [[ $drv == json-file ]] && drv=""
                ui_yesno "Log limits" "Docker restarts now; containers stop for a few seconds.${drv:+
This changes the log driver from $drv to json-file.}${nc:+
These do NOT start again by themselves: $nc}
Continue?" || continue
                ui_info "Log limits" "Restarting Docker..."
                if dk_log_set "$size" "$files"; then _dk_after_text | ui_text "Log limits"
                else ui_msg "Log limits" "Not set: $DK_REASON"; fi ;;
            list)
                { local u; u=$(dk_unlimited)
                  if [[ -n $u ]]; then echo "Running containers without a log limit:"; sed 's/^/  /' <<<"$u"
                  else echo "Every running container has a log limit."; fi; } | ui_text "Log limits" ;;
            apply)
                ui_yesno "Log limits" "Recreate Database, Deploy apps and the Cloudflare tunnel now? Each stops for a few seconds." || continue
                ui_info "Log limits" "Recreating..."
                dk_recreate_ours | ui_text "Log limits" ;;
        esac
    done
}
