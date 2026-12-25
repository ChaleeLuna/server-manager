# shellcheck shell=bash
# =============================================================================
#  44-docker/disk.sh - what Docker keeps on disk, and freeing it safely: never
#  volumes, never this tool's own containers
# =============================================================================

# dk_to_bytes <size>  - "1.2GB" / "512MB" / "12.5kB" / "0B" (a trailing " (45%)" is ignored)
dk_to_bytes() {
    awk -v s="$1" 'BEGIN {
        sub(/ .*/, "", s); match(s, /^[0-9.]+/); n = substr(s, 1, RLENGTH) + 0
        u = toupper(substr(s, RLENGTH + 1)); sub(/I?B$/, "", u)
        m = 1; if (u == "K") m = 1e3; else if (u == "M") m = 1e6; else if (u == "G") m = 1e9; else if (u == "T") m = 1e12
        printf "%.0f\n", n * m }'
}

# _dk_df  - "<type>|<count>|<in use>|<size>|<can be freed>" per kind (no jq needed)
_dk_df() { docker system df --format '{{.Type}}|{{.TotalCount}}|{{.Active}}|{{.Size}}|{{.Reclaimable}}'; }

# dk_used_bytes  - bytes Docker uses on disk (images, containers, volumes, build cache)
dk_used_bytes() {
    local ty n a s r t=0
    while IFS='|' read -r ty n a s r; do [[ -n $s ]] && t=$(( t + $(dk_to_bytes "$s") )); done < <(_dk_df 2>/dev/null)
    echo "$t"
}

_dk_root() { local d; d=$(docker info -f '{{.DockerRootDir}}' 2>/dev/null); [[ -d $d ]] && echo "$d" || echo /; }
_dk_free_kb() { df -Pk "$(_dk_root)" | awk 'NR == 2 {print $4}'; }

# dk_df_text  - the Disk usage screen
dk_df_text() {
    local root df ty n a sz rc; root=$(_dk_root)
    df=$(_dk_df 2>&1) || { echo "Could not ask Docker:"; echo "$df"; return; }
    echo "Docker data: $root   free: $(human_kb "$(_dk_free_kb)")"
    echo
    printf '%-12s %8s %9s %10s  %s\n' "" count "in use" size "can be freed"
    while IFS='|' read -r ty n a sz rc; do
        [[ -n $ty ]] || continue
        case $ty in Images) ty=Images ;; Containers) ty=Containers ;; "Local Volumes") ty=Volumes ;; "Build Cache") ty="Build cache" ;; esac
        printf '%-12s %8s %9s %10s  %s\n' "$ty" "$n" "$a" "$sz" "$rc"
    done <<<"$df"
    echo
    echo "Volumes hold data (databases, uploads) - this tool never deletes them."
    local v; v=$(docker volume ls -qf dangling=true 2>/dev/null)
    if [[ -n $v ]]; then echo "Volumes no container uses (kept):"; sed 's/^/  /' <<<"$v"; fi
}

# dk_removable_stopped  - stopped containers that are not this tool's
dk_removable_stopped() {
    local n p
    docker ps -a --filter status=exited --filter status=created \
        --format '{{.Names}}|{{.Label "com.docker.compose.project"}}' 2>/dev/null |
        while IFS='|' read -r n p; do [[ -n $n ]] && ! dk_owned "$n" "$p" && echo "$n"; done
}

_dk_rm_stopped() { local n; for n in $(dk_removable_stopped); do docker rm "$n"; done; }

# dk_clean_safe  - stopped containers (not ours), old builds, build cache; prints what it did
dk_clean_safe() {
    echo "--- stopped containers"; _dk_rm_stopped
    echo "--- old builds (<none> images)"; docker image prune -f
    echo "--- build cache"; docker builder prune -f
    log "OK   docker safe cleanup"
}

dk_cleanup_menu() {
    local sel before after s
    sel=$(UI_NOTAGS=1 ui_checklist "Docker disk" "Free on the Docker disk: $(human_kb "$(_dk_free_kb)")
Volumes are never deleted. Enter = clean." \
        stopped   "Stopped containers - not this tool's apps, database or tunnel" ON \
        dangling  "Old builds - <none> images" ON \
        cache     "Build cache - next build is slower" ON \
        allimages "All unused images - pulled again when needed" OFF) || return
    [[ -n $sel ]] || return
    before=$(_dk_free_kb)
    [[ $UI != plain ]] && clear
    echo "==== Freeing Docker disk space ===="
    for s in $sel; do
        s=${s//\"/}
        case $s in
            stopped)   echo "--- stopped containers"; _dk_rm_stopped ;;
            dangling)  echo "--- old builds"; docker image prune -f ;;
            cache)     echo "--- build cache"; docker builder prune -f ;;
            allimages) echo "--- all unused images"; docker image prune -a -f ;;
        esac
        log "OK   docker cleanup $s"
    done
    after=$(_dk_free_kb)
    echo
    echo "Freed: $(human_kb $(( after > before ? after - before : 0 )))   (free now: $(human_kb "$after"))"
    read -rp "Press Enter to continue..." _ </dev/tty
}

dk_disk_menu() {
    local c
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "Disk usage" "Docker uses $(human_kb $(( $(dk_used_bytes) / 1024 ))) on disk." \
            show  "Show usage - images, containers, volumes, build cache" \
            clean "Free space - old builds, build cache, stopped containers") || return
        case $c in
            show)  dk_df_text | ui_text "Docker disk usage" ;;
            clean) dk_cleanup_menu ;;
        esac
    done
}
