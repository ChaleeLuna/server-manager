# shellcheck shell=bash
# =============================================================================
#  lib/core.sh - shared configuration, logging, helpers and module registry
# =============================================================================

APP="server-manager"
VERSION="1.14.0"
LOG_FILE="/var/log/server-manager.log"
STATE_DIR="/var/lib/server-manager"
TOOL_OLD_DIRS="$STATE_DIR/old-tool-dirs"   # where the tool was before Updates > Folders
CONF_DIR="/etc/server-manager"     # settings (alerts, telegram) - root only
SHOW_SYSTEM=0                      # 1 = also list system users / groups
ADMIN="${SUDO_USER:-$(logname 2>/dev/null || echo root)}"
TMP_FILE=""

MODULE_IDS=()
MODULE_LABELS=()
MODULE_FUNCS=()

core_init() {
    local cmd
    for cmd in useradd usermod userdel groupadd groupmod groupdel gpasswd chpasswd chage getent awk fold; do
        command -v "$cmd" >/dev/null 2>&1 || { echo "Missing command: $cmd" >&2; return 1; }
    done

    # older versions kept their data in /var/lib/usermgr
    [[ -d /var/lib/usermgr && ! -e $STATE_DIR ]] && mv /var/lib/usermgr "$STATE_DIR"
    mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR"
    touch "$LOG_FILE" && chmod 600 "$LOG_FILE"
    migrate_old_names

    if [[ -n "${SERVER_MANAGER_UI:-${USERMGR_UI:-}}" ]]; then
        UI="${SERVER_MANAGER_UI:-$USERMGR_UI}"
    elif command -v whiptail >/dev/null 2>&1; then
        UI=whiptail
    elif command -v dialog >/dev/null 2>&1; then
        UI=dialog
    else
        UI=plain
    fi

    TMP_FILE="$(mktemp)"
    trap 'rm -f "$TMP_FILE"; [[ $UI != plain ]] && clear' EXIT
}

# --- logging / command runner ------------------------------------------------
log() { printf '%s [%s] %s\n' "$(date '+%F %T')" "$ADMIN" "$*" >>"$LOG_FILE"; }

# Run a command, log it, show its error. Never pass secrets as arguments.
run() {
    local out
    if out=$("$@" 2>&1); then
        log "OK   $*"
        return 0
    fi
    log "FAIL $* :: $out"
    ui_msg "Error" "Command failed:
$*

$out"
    return 1
}

# --- folders ---------------------------------------------------------------------
# in_opt <new> <old>  - the folder to use: the old one while it still holds something and was
# not moved (Updates > Folders leaves a link there), else the new one
in_opt() {
    if [[ -d $2 && ! -L $2 && -n $(find "$2" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null) ]]; then echo "$2"; else echo "$1"; fi
}

# --- small helpers -------------------------------------------------------------
# prints "  <message>" when stdin is empty, otherwise passes it through
or_none() { awk -v msg="${1:-(none)}" '{print} END {if (NR == 0) print "  " msg}'; }

# human_kb <kilobytes>  -> 1.5G / 512M
human_kb() {
    awk -v k="${1:-0}" 'BEGIN { split("K M G T", u, " "); i = 1
        while (k >= 1024 && i < 4) { k /= 1024; i++ }
        printf((k < 10 && i > 1) ? "%.1f%s" : "%.0f%s", k, u[i]) }'
}

# level_mark CRIT|WARN|INFO|OK  -> [!!] [!] [i] [ok]
level_mark() {
    case $1 in CRIT) echo "[!!]" ;; WARN) echo "[!] " ;; INFO) echo "[i] " ;; *) echo "[ok]" ;; esac
}

# bar <percent> [width]  -> [#####.....]
bar() {
    local p=${1%.*} w=${2:-20} n
    (( p < 0 )) && p=0; (( p > 100 )) && p=100
    n=$(( p * w / 100 ))
    printf '[%s%s]' "$(printf '%*s' "$n" '' | tr ' ' '#')" "$(printf '%*s' $(( w - n )) '' | tr ' ' '.')"
}

pkg_mgr() {
    if command -v apt-get >/dev/null; then echo apt
    elif command -v dnf >/dev/null; then echo dnf
    else echo none; fi
}

valid_name()   { [[ "$1" =~ ^[a-z_][a-z0-9_.-]{0,31}$ ]]; }
user_exists()  { getent passwd "$1" >/dev/null; }
group_exists() { getent group  "$1" >/dev/null; }

uid_min() {
    local m; m=$(awk '/^UID_MIN/{print $2}' /etc/login.defs 2>/dev/null)
    echo "${m:-1000}"
}

os_name() {
    local PRETTY_NAME=""
    # shellcheck disable=SC1091
    [[ -r /etc/os-release ]] && . /etc/os-release
    echo "${PRETTY_NAME:-Linux}"
}

# --- module registry -----------------------------------------------------------
# source_module_files <dir>  - loads every *.sh of a module except module.sh
source_module_files() {
    local f
    for f in "$1"/*.sh; do
        # shellcheck disable=SC1090
        [[ $(basename "$f") == module.sh ]] || source "$f"
    done
}

# register_module <id> "<label>" <menu_function>
# Rename files written by older versions (named "usermgr") to the server-manager names.
# Each step is checked; on any problem the old file is put back.
migrate_old_names() {
    local f new moved=()
    # sudo rules
    for f in /etc/sudoers.d/usermgr-*; do
        [[ -f $f ]] || continue
        new="/etc/sudoers.d/server-manager-$(basename "$f" | sed 's/^usermgr-//; s/\./_/g')"
        [[ -e $new ]] || { mv "$f" "$new" && moved+=("$new:$f"); }
    done
    if (( ${#moved[@]} )) && ! visudo -c >/dev/null 2>&1; then
        for f in "${moved[@]}"; do mv "${f%%:*}" "${f#*:}"; done
        log "FAIL migrate sudoers names (visudo check failed) - kept old names"
    elif (( ${#moved[@]} )); then
        log "migrated ${#moved[@]} sudo rule file(s) to server-manager-*"
    fi
    # sshd drop-ins
    moved=()
    for f in /etc/ssh/sshd_config.d/*-usermgr-*.conf; do
        [[ -f $f ]] || continue
        new=${f/-usermgr-/-server-manager-}
        [[ -e $new ]] || { mv "$f" "$new" && moved+=("$new:$f"); }
    done
    if (( ${#moved[@]} )); then
        mkdir -p /run/sshd                       # sshd -t needs it
        if "$(command -v sshd || echo /usr/sbin/sshd)" -t >/dev/null 2>&1; then
            systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null
            log "migrated ${#moved[@]} sshd config file(s) to *-server-manager-*.conf"
        else
            for f in "${moved[@]}"; do mv "${f%%:*}" "${f#*:}"; done
            log "FAIL migrate sshd config names (sshd -t failed) - kept old names"
        fi
    fi
    # fail2ban jail, home backups
    if [[ -f /etc/fail2ban/jail.d/usermgr-sshd.local && ! -e /etc/fail2ban/jail.d/server-manager-sshd.local ]]; then
        mv /etc/fail2ban/jail.d/usermgr-sshd.local /etc/fail2ban/jail.d/server-manager-sshd.local
        fail2ban-client reload >/dev/null 2>&1
        log "migrated fail2ban jail file to server-manager-sshd.local"
    fi
    [[ -d /root/usermgr-backup && ! -e /root/server-manager-backup ]] && mv /root/usermgr-backup /root/server-manager-backup
    # v3.0 saved alert settings to /alerts.conf by mistake (CONF_DIR was not set yet)
    if [[ -f /alerts.conf && ! -e $CONF_DIR/alerts.conf ]] && head -n1 /alerts.conf | grep -q '^# server-manager alert settings'; then
        mkdir -p "$CONF_DIR" && chmod 700 "$CONF_DIR"
        mv /alerts.conf "$CONF_DIR/alerts.conf" && chmod 600 "$CONF_DIR/alerts.conf"
        log "migrated /alerts.conf to $CONF_DIR/alerts.conf"
    fi
    return 0
}

register_module() {
    MODULE_IDS+=("$1")
    MODULE_LABELS+=("$2")
    MODULE_FUNCS+=("$3")
}

# --- main menu -------------------------------------------------------------------
# register_module "<NAME IN CAPITALS>" "<short description>" <function>
main_menu() {
    local c i items=()
    for i in "${!MODULE_IDS[@]}"; do
        items+=("${MODULE_IDS[i]}" "${MODULE_LABELS[i]}")
    done
    while :; do
        c=$(ui_menu "$APP v$VERSION" "Host: $(hostname | cut -c1-24)   OS: $(os_name | cut -c1-28)   Up: $(uptime_short)
Choose a menu.  Esc = exit." "${items[@]}") || break
        for i in "${!MODULE_IDS[@]}"; do
            [[ ${MODULE_IDS[i]} == "$c" ]] && "${MODULE_FUNCS[i]}"
        done
    done
}

