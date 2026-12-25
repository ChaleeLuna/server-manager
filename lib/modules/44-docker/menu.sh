# shellcheck shell=bash
# =============================================================================
#  44-docker/menu.sh - the Docker menu and its header
# =============================================================================

# dk_counts  - prints "<running> <paused> <stopped>"
dk_counts() {
    docker ps -a --format '{{.State}}' 2>/dev/null |
        awk '$1 == "running" {r++; next} $1 == "paused" {p++; next} NF {s++} END {print r + 0, p + 0, s + 0}'
}

# dk_header <state>  - the menu text for that docker_state
dk_header() {
    local r p s b
    case $1 in
        none)      echo "Docker is not installed." ;;
        nocompose) echo "Docker is installed, but its compose plugin is missing. Use Install." ;;
        stopped)   echo "Docker is installed but not running." ;;
        *)         read -r r p s < <(dk_counts)
                   _dk_used_fresh; b=$DK_USED
                   printf '%s running' "$r"; (( p > 0 )) && printf ' · %s paused' "$p"; printf ' · %s stopped' "$s"
                   (( b > 0 )) && printf ' · %s used' "$(human_kb $(( b / 1024 )))"
                   echo ;;
    esac
}

# _dk_blocked <state>  - why the item cannot run yet; 0 = it can
_dk_blocked() {
    case $1 in
        ready)     return 1 ;;
        none)      ui_msg "Docker" "Install Docker first: Docker > Install." ;;
        nocompose) ui_msg "Docker" "Install the compose plugin first: Docker > Install." ;;
        stopped)   ui_msg "Docker" "Start Docker first: Docker > Start Docker." ;;
    esac
    return 0
}

dk_menu() {
    local c st first
    while :; do
        st=$(docker_state)
        [[ $st == ready ]] && _dk_used_fresh          # here, so the header's subshell finds it cached
        first=()
        [[ $st == stopped ]] && first=(
            start      "Start Docker - systemctl enable --now docker")
        c=$(UI_NOTAGS=1 ui_menu "Docker" "$(dk_header "$st")" "${first[@]}" \
            containers "Containers - list, start/stop/restart, logs, shell" \
            disk       "Disk usage - images, build cache, volumes; free space" \
            ports      "Open ports - containers reachable from outside" \
            logs       "Log limits - cap each container's log (now: $(dk_log_state))" \
            install    "Install - Docker Engine + compose plugin" \
            help       "Help - what each part does") || return
        case $c in
            start)      run systemctl enable --now docker
                        docker_ready || ui_msg "Docker" "Docker did not start. See: journalctl -u docker -n 50" ;;
            containers) _dk_blocked "$st" || dk_containers ;;
            disk)       _dk_blocked "$st" || dk_disk_menu ;;
            ports)      _dk_blocked "$st" || dk_ports_text | ui_text "Open ports" ;;
            logs)       _dk_blocked "$st" || dk_logs_menu ;;
            install)    if [[ $st == ready ]]; then ui_msg "Docker" "Docker is ready: $(docker --version 2>/dev/null)"
                        else docker_install "Docker" "Docker > Install"; fi ;;
            help)       dk_help ;;
        esac
    done
}
