# shellcheck shell=bash
# =============================================================================
#  shared/docker.sh - is Docker ready, and installing it (used by the Docker,
#  Database and Deploy menus)
# =============================================================================

_dk_have_cmd() { command -v docker >/dev/null 2>&1; }

# docker_state  - prints none | nocompose | stopped (daemon down) | ready
docker_state() {
    _dk_have_cmd || { echo none; return; }
    docker compose version >/dev/null 2>&1 || { echo nocompose; return; }
    docker info >/dev/null 2>&1 || { echo stopped; return; }
    echo ready
}
docker_ready() { [[ $(docker_state) == ready ]]; }

# docker_fail_hint <output file>  - the likely reason an install failed, or nothing
docker_fail_hint() {
    if grep -q 'not valid yet' "$1" 2>/dev/null; then
        echo "The server clock is wrong: Server Settings > Date & time > Sync ON"
    elif grep -q 'No space left on device' "$1" 2>/dev/null; then
        echo "The disk is full: Disk Manager > Free disk space"
    fi
}

# _dk_get_docker <output file>  - Docker's official script; output also saved to the file
_dk_get_docker() {
    local s; s=$(mktemp)
    { curl -fsSL -o "$s" https://get.docker.com && sh "$s"; } 2>&1 | tee "$1"
    local rc=${PIPESTATUS[0]}; rm -f "$s"; return "$rc"
}
_dk_apt_compose() {
    { apt-get install -y docker-compose-plugin || apt-get install -y docker-compose-v2; } 2>&1 | tee "$1"
    return "${PIPESTATUS[0]}"
}

# _dk_failed <title> <what> <output file> <by hand> <come-back path>
_dk_failed() {
    local hint; hint=$(docker_fail_hint "$3")
    ui_msg "$1" "$2 could not be installed.${hint:+
$hint}
Try by hand:
  $4
then come back to: $5."
}

# _dk_not_running <title>  - Docker is there but its service would not start
_dk_not_running() {
    ui_msg "$1" "Docker is installed but did not start. See why:
  journalctl -u docker -n 50
then try: systemctl start docker"
}

# docker_install <title> <come-back path>  - 0 when Docker is ready afterwards
docker_install() {
    local title=$1 back=$2 out st
    st=$(docker_state)
    case $st in
        ready)     return 0 ;;
        nocompose) docker_install_compose "$title" "$back"; return ;;
        stopped)   systemctl enable --now docker >/dev/null 2>&1; docker_ready && return 0
                   _dk_not_running "$title"; return 1 ;;
    esac
    if [[ $st == none ]]; then
        ui_yesno "Install Docker" "Docker is not installed. Install it now with Docker's official script
(https://get.docker.com)? It adds Docker's package source and installs
docker and the compose plugin." || return 1
        out=$(mktemp)
        run_visible "Installing Docker" _dk_get_docker "$out"
        systemctl enable --now docker >/dev/null 2>&1
    fi
    if docker_ready; then log "OK   docker installed (get.docker.com)"; rm -f "$out"; return 0; fi
    [[ $(docker_state) == stopped ]] && { _dk_not_running "$title"; rm -f "$out"; return 1; }
    log "FAIL docker install"
    _dk_failed "$title" "Docker" "$out" "curl -fsSL https://get.docker.com | sh" "$back"
    rm -f "$out"; return 1
}

# docker_install_compose <title> [come-back path]  - the compose plugin from apt
docker_install_compose() {
    local out; out=$(mktemp)
    ui_yesno "Install Docker" "Docker is installed, but its compose plugin is missing. Install it now
(apt-get install docker-compose-plugin)?" || { rm -f "$out"; return 1; }
    run_visible "Installing the compose plugin" _dk_apt_compose "$out"
    if docker compose version >/dev/null 2>&1; then
        rm -f "$out"; log "OK   compose plugin installed"
        docker_ready && return 0
        _dk_not_running "$1"; return 1
    fi
    _dk_failed "$1" "The compose plugin" "$out" "apt install docker-compose-plugin   (or docker-compose-v2)" "${2:-Docker > Install}"
    rm -f "$out"; return 1
}

# docker_need <title> <come-back path>  - 0 when ready; otherwise offers the fix or says it
docker_need() {
    case $(docker_state) in
        ready)     return 0 ;;
        none)      docker_install "$1" "$2" ;;
        nocompose) docker_install_compose "$1" "$2" ;;
        stopped)   ui_msg "$1" "Docker is installed but not running. Start it: Docker > Start Docker
(or: systemctl start docker)"; return 1 ;;
    esac
}

# ---- containers stopped on purpose (Docker > Containers > Stop, Database > Stop) -----------
# A marker file per container: Alerts never call such a container "down".
_dk_stopped_dir() { echo "${DK_STOPPED_DIR:-$STATE_DIR/stopped-on-purpose}"; }
_dk_marker_name_ok() { [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; }
docker_mark_stopped() {
    _dk_marker_name_ok "${1:-}" || return 0
    local d; d=$(_dk_stopped_dir); mkdir -p "$d" && : >"$d/$1"
}
docker_unmark_stopped() {
    local n d; d=$(_dk_stopped_dir)
    for n in "$@"; do _dk_marker_name_ok "$n" && rm -f "$d/$n"; done
    return 0
}
docker_stopped_on_purpose() { _dk_marker_name_ok "${1:-}" && [[ -f $(_dk_stopped_dir)/$1 ]]; }
