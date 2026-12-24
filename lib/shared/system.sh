# shellcheck shell=bash
# =============================================================================
#  shared/system.sh - system facts and the "changes made" registry
#
#  Every change this module makes is recorded in $OPT_DIR/<id>.applied (what was
#  done) and, for kernel settings, $OPT_DIR/<id>.orig (values before), so each
#  change can be undone from: Optimization > Changes made by this tool.
# =============================================================================

OPT_DIR="$STATE_DIR/optimize"
OPT_SYSCTL_PREFIX="/etc/sysctl.d/90-server-manager-"
mkdir -p "$OPT_DIR"

# --- facts ------------------------------------------------------------------------
mem_kb()      { awk -v k="$1:" '$1 == k {print $2}' /proc/meminfo; }
ram_kb()      { mem_kb MemTotal; }
avail_kb()    { mem_kb MemAvailable; }
swap_kb()     { mem_kb SwapTotal; }
swapfree_kb() { mem_kb SwapFree; }
cores()       { nproc 2>/dev/null || echo 1; }
load15()      { awk '{print $3}' /proc/loadavg; }
has_systemd() { [[ -d /run/systemd/system ]]; }

in_container() {
    systemd-detect-virt -cq 2>/dev/null && return 0
    [[ -f /.dockerenv || -f /run/.containerenv ]] && return 0
    grep -qa 'container=' /proc/1/environ 2>/dev/null
}
virt_name() {
    in_container && { echo "container ($(systemd-detect-virt -c 2>/dev/null || echo docker/lxc))"; return; }
    local v; v=$(systemd-detect-virt 2>/dev/null) || v="none"
    [[ $v == none ]] && echo "physical machine" || echo "$v"
}
has_ssd() { lsblk -dno ROTA 2>/dev/null | grep -qx '0'; }

# percent used per real filesystem: "<use%> <mount>"
disk_usage_list() {
    df -P -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs 2>/dev/null \
        | awk 'NR > 1 {gsub("%", "", $5); print $5, $6}'
}
inode_usage_list() {
    df -Pi -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs 2>/dev/null \
        | awk 'NR > 1 && $5 != "-" {gsub("%", "", $5); print $5, $6}'
}

failed_services() { has_systemd && systemctl list-units --type=service --state=failed --no-legend --plain 2>/dev/null | awk '{print $1}'; }

oom_events() { # number of out-of-memory kills in the last 7 days
    if has_systemd; then
        journalctl -k -q --since "-7d" 2>/dev/null | grep -ciE 'out of memory|oom-kill'
    else
        dmesg 2>/dev/null | grep -ciE 'out of memory|oom-kill'
    fi
}

# --- changes registry ------------------------------------------------------------------
opt_mark()       { printf '%s\n%s by %s\n' "$2" "$(date '+%F %T')" "$ADMIN" >"$OPT_DIR/$1.applied"; log "OPT  $1: $2"; }
opt_unmark()     { rm -f "$OPT_DIR/$1.applied" "$OPT_DIR/$1.orig"; }
opt_is_applied() { [[ -f "$OPT_DIR/$1.applied" ]]; }

# opt_sysctl_apply <id> "<description>" key=value ...
#   writes /etc/sysctl.d/90-server-manager-<id>.conf, applies it now,
#   remembers the old values for undo
opt_sysctl_apply() {
    local id="$1" desc="$2"; shift 2
    local f="${OPT_SYSCTL_PREFIX}${id}.conf" orig="$OPT_DIR/$id.orig" kv out keys=() skipped=()
    # only keys this kernel has (e.g. some net.* keys do not exist in containers)
    for kv in "$@"; do
        if [[ -e /proc/sys/$(tr . / <<<"${kv%%=*}") ]]; then keys+=("$kv"); else skipped+=("${kv%%=*}"); fi
    done
    if (( ${#keys[@]} == 0 )); then
        ui_msg "Not supported" "This kernel does not have these settings: ${skipped[*]}"; return 1
    fi
    if [[ ! -f $orig ]]; then
        for kv in "${keys[@]}"; do printf '%s=%s\n' "${kv%%=*}" "$(sysctl -n "${kv%%=*}" 2>/dev/null)"; done >"$orig"
    fi
    {
        echo "# Managed by server-manager ($id): $desc"
        echo "# Undo: Optimization > Changes made by this tool"
        for kv in "${keys[@]}"; do echo "${kv%%=*} = ${kv#*=}"; done
    } >"$f"
    if out=$(sysctl -p "$f" 2>&1); then
        opt_mark "$id" "$desc ($(printf '%s ' "${keys[@]}"))"
        (( ${#skipped[@]} )) && log "NOTE sysctl $id skipped (not in kernel): ${skipped[*]}"
        return 0
    fi
    opt_sysctl_undo "$id" quiet          # put back anything applied before the error
    log "FAIL sysctl $id: $out"
    ui_msg "Error" "The kernel refused the setting - everything was put back:
$out"
    return 1
}

opt_sysctl_undo() { # id [quiet]
    local id="$1" k v
    rm -f "${OPT_SYSCTL_PREFIX}${id}.conf"
    if [[ -f "$OPT_DIR/$id.orig" ]]; then
        while IFS='=' read -r k v; do
            [[ -n $k && -n $v ]] && sysctl -w "$k=$v" >/dev/null 2>&1
        done <"$OPT_DIR/$id.orig"
    fi
    opt_unmark "$id"
    log "UNDO sysctl $id"
}

# cached <key> <seconds> <command...>  - output of a slow command, reused for <seconds>
CACHE_DIR="$STATE_DIR/cache"
cached() {
    local f="$CACHE_DIR/$1" ttl="$2"; shift 2
    if [[ -f $f ]] && (( $(date +%s) - $(stat -c %Y "$f") < ttl )); then cat "$f"; return; fi
    mkdir -p "$CACHE_DIR"
    "$@" >"$f.tmp" 2>/dev/null; mv -f "$f.tmp" "$f"; cat "$f"
}
cache_clear() { rm -f "$CACHE_DIR/$1"*; }   # cache_clear <key prefix>

# 3d 4h / 5h 12m
uptime_short() {
    awk '{d = int($1 / 86400); h = int($1 % 86400 / 3600); m = int($1 % 3600 / 60)
          if (d) printf "%dd %dh\n", d, h; else printf "%dh %dm\n", h, m}' /proc/uptime
}
