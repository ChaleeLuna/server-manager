# shellcheck shell=bash
# =============================================================================
#  70-ram/ram.sh - memory status, out-of-memory kills, memory limits per app
# =============================================================================

opt_show_oom() {
    {
        echo "Programs killed because the server ran out of memory (last 7 days):"
        echo
        if has_systemd; then journalctl -k -q --since "-7d" --no-pager 2>/dev/null
        else dmesg 2>/dev/null; fi | grep -iE 'out of memory|oom-kill|killed process' | tail -n 30 | or_none "nothing found"
        echo
        echo "What to do: add swap, give the server more RAM, or limit the program"
        echo "(for systemd services: MemoryMax= in the service settings)."
    } | ui_text "Out-of-memory kills"
}

ram_status() {
    local total avail used cache sw swf
    total=$(ram_kb); avail=$(avail_kb)
    cache=$(awk '/^(Buffers|Cached|SReclaimable):/ {s += $2} END {print s + 0}' /proc/meminfo)
    used=$(( total - avail ))
    sw=$(swap_kb); swf=$(swapfree_kb)
    {
        printf '  RAM    %s  %s of %s used by programs\n' "$(bar $(( used * 100 / total )) 20)" "$(human_kb "$used")" "$(human_kb "$total")"
        printf '  Cache  %s  (borrowed for speed, given back when needed)\n' "$(human_kb "$cache")"
        printf '  Free   %s  available for new programs\n' "$(human_kb "$avail")"
        if (( sw )); then
            printf '  Swap   %s  %s of %s\n' "$(bar $(( (sw - swf) * 100 / sw )) 20)" "$(human_kb $(( sw - swf )))" "$(human_kb "$sw")"
        else
            echo "  Swap   none  (RAM Manager > Swap to add)"
        fi
        echo
        echo "  Linux fills idle RAM with cache - that is good, not a problem."
        echo "  Watch 'available': under 10% means the server is short on RAM."
        echo
        echo "PROGRAMS BY MEMORY (all processes with the same name added up)"
        { printf 'RAM\tCOUNT\tPROGRAM\n'
          ps -eo rss=,comm= | awk '{m[$2] += $1; n[$2]++} END {for (k in m) print m[k], n[k], k}' | sort -rn | head -n 12 \
            | while read -r kb n p; do printf '%s\t%s\t%s\n' "$(human_kb "$kb")" "$n" "$p"; done
        } | table 3 | sed 's/^/  /'
        if has_systemd; then
            echo
            echo "SERVICES BY MEMORY (with memory limit, if set)"
            { printf 'RAM\tLIMIT\tSERVICE\n'; _service_mem_rows | head -n 12; } | table 3 | sed 's/^/  /'
        fi
    } | ui_text "Memory"
}

# "<ram>\t<limit>\t<service>" for running services, biggest first
_service_mem_rows() {
    local u cur max
    systemctl list-units --type=service --state=running --no-legend --plain 2>/dev/null | awk '{print $1}' \
        | while read -r u; do
            cur=$(systemctl show -p MemoryCurrent --value "$u" 2>/dev/null)
            [[ $cur =~ ^[0-9]+$ ]] || continue
            max=$(_mem_limit "$u")
            printf '%s\t%s\t%s\n' "$cur" "$max" "${u%.service}"
        done | sort -rn | while IFS=$'\t' read -r cur max u; do
            printf '%s\t%s\t%s\n' "$(human_kb $(( cur / 1024 )))" "$max" "$u"
        done
}

cgroup_v2() { [[ $(stat -fc %T /sys/fs/cgroup 2>/dev/null) == cgroup2fs ]]; }
_mem_key() { if cgroup_v2; then echo MemoryMax; else echo MemoryLimit; fi; }

# human limit of a unit, or "-"
_mem_limit() {
    local v; v=$(systemctl show -p "$(_mem_key)" --value "$1" 2>/dev/null)
    if [[ $v =~ ^[0-9]+$ ]]; then human_kb $(( v / 1024 )); else echo "-"; fi
}

# ---- memory limits per app ---------------------------------------------------
limits_menu() {
    has_systemd || { ui_msg "Memory limits" "This needs systemd, which is not running here."; return; }
    local c
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "Memory limits" "A limit stops one program from eating all RAM and taking the whole
server down. Over the limit the program is slowed, then restarted -
the rest of the server keeps working." \
            list    "Show limits - services, memory used and limits (only shows)" \
            set     "Set a limit - cap how much RAM one service may use" \
            remove  "Remove a limit - the service may use any RAM again" \
            docker  "Docker containers - memory used and limits") || return
        case $c in
            list)   { printf 'RAM\tLIMIT\tSERVICE\n'; _service_mem_rows; } | table 3 | ui_text "Services by memory" ;;
            set)    limit_set ;;
            remove) limit_remove ;;
            docker) docker_limits ;;
        esac
    done
}

_pick_service_mem() { # title text
    local items=() ram max u
    while IFS=$'\t' read -r ram max u; do
        items+=("$u" "$(printf '%-9s limit %s' "$ram" "$max")")
    done < <(_service_mem_rows)
    (( ${#items[@]} )) || { ui_msg "$1" "No running services found."; return 1; }
    ui_menu "$1" "$2" "${items[@]}"
}

# _limit_items <used bytes>  - sets ITEMS: sizes above what is used now, up to the server's RAM
_limit_items() {
    local s mb used=$(( ${1:-0} / 1048576 )) total=$(( $(ram_kb) / 1024 ))
    ITEMS=()
    for s in 128M 256M 512M 1G 2G 4G 8G 16G 32G 64G; do
        mb=${s%?}; [[ $s == *G ]] && mb=$(( mb * 1024 ))
        (( mb > used && mb <= total )) || continue
        if (( used == 0 )); then ITEMS+=("$s" "")
        elif (( mb * 10 < used * 15 )); then ITEMS+=("$s" "tight - close to what it uses now")
        else ITEMS+=("$s" "$(( mb / used )) x what it uses now"); fi
    done
}

limit_set() {
    local svc cur size key ITEMS
    svc=$(_pick_service_mem "Set memory limit" "Choose the service (biggest first).") || return
    case $svc in
        ssh|sshd|systemd-*|dbus*|user@*)
            ui_msg "Set memory limit" "$svc is a core service - limiting it could lock you out or break the system."; return ;;
    esac
    cur=$(systemctl show -p MemoryCurrent --value "$svc" 2>/dev/null)
    [[ $cur =~ ^[0-9]{1,15}$ ]] || cur=0                     # "[not set]", or a huge number for "unknown"
    _limit_items "$cur"
    size=$(choose "Set memory limit" "$svc uses $(human_kb $(( ${cur:-0} / 1024 ))) now. Server RAM: $(human_kb "$(ram_kb)").
Leave room above normal use - a limit that is
too low makes the program restart again and again." "" "New limit, e.g. 512M or 2G:" "${ITEMS[@]}") || return
    size=${size^^}
    [[ $size =~ ^[0-9]+[MG]$ ]] || { ui_msg "Set memory limit" "Write the size like 512M or 2G."; return; }
    local bytes=${size%?}; [[ $size == *G ]] && bytes=$(( bytes * 1024 )); bytes=$(( bytes * 1024 * 1024 ))
    if (( bytes < ${cur:-0} )); then
        ui_yesno "Set memory limit" "$size is LESS than $svc uses right now - it will be slowed or restarted at once.
Continue anyway?" || return
    fi
    if (( bytes < 64 * 1024 * 1024 )); then ui_msg "Set memory limit" "Too small - use at least 64M."; return; fi
    key=$(_mem_key)
    if cgroup_v2; then
        # MemoryHigh = soft limit (slow down + reclaim) at 90%, MemoryMax = hard limit
        run systemctl set-property "$svc" "MemoryMax=$size" "MemoryHigh=$(( bytes * 9 / 10 ))" || return
    else
        run systemctl set-property "$svc" "$key=$size" || return
    fi
    log "memory limit $svc = $size"
    ui_msg "Set memory limit" "$svc is limited to $size (kept after reboot, no restart needed).
Stored in /etc/systemd/system.control/$svc.service.d/"
}

limit_remove() {
    local items=() ram max u svc
    while IFS=$'\t' read -r ram max u; do
        [[ $max == "-" ]] || items+=("$u" "$(printf '%-9s limit %s' "$ram" "$max")")
    done < <(_service_mem_rows)
    (( ${#items[@]} )) || { ui_msg "Remove limit" "No running service has a memory limit."; return; }
    svc=$(ui_menu "Remove limit" "Services with a memory limit:" "${items[@]}") || return
    ui_yesno "Remove limit" "Remove the memory limit of $svc?" || return
    local d="/etc/systemd/system.control/$svc.service.d"
    rm -f "$d"/50-MemoryMax.conf "$d"/50-MemoryHigh.conf "$d"/50-MemoryLimit.conf
    rmdir "$d" 2>/dev/null
    systemctl daemon-reload
    if cgroup_v2; then systemctl set-property --runtime "$svc" MemoryMax=infinity MemoryHigh=infinity
    else systemctl set-property --runtime "$svc" MemoryLimit=infinity; fi
    log "memory limit $svc removed"
    if [[ $(_mem_limit "$svc") != "-" ]]; then
        ui_msg "Remove limit" "The limit is gone from this tool's settings, but $svc still has one: $(_mem_limit "$svc").
It is set in the service's own file - see:  systemctl cat $svc"
    else
        ui_msg "Remove limit" "$svc has no memory limit now."
    fi
}

docker_limits() {
    command -v docker >/dev/null || { ui_msg "Docker" "Docker is not installed."; return; }
    local items=() id name mem lim c size ITEMS
    while IFS=$'\t' read -r id name mem; do
        lim=$(docker inspect -f '{{.HostConfig.Memory}}' "$id" 2>/dev/null)
        [[ $lim =~ ^[1-9][0-9]*$ ]] && lim=$(human_kb $(( lim / 1024 ))) || lim="-"
        items+=("$name" "$(printf '%-22s limit %s' "$mem" "$lim")")
    done < <(docker stats --no-stream --format '{{.ID}}\t{{.Name}}\t{{.MemUsage}}' 2>/dev/null)
    (( ${#items[@]} )) || { ui_msg "Docker" "No running containers."; return; }
    c=$(ui_menu "Docker containers" "Memory used / limit. Choose one to set its limit." "${items[@]}") || return
    _limit_items 0
    size=$(choose "Docker limit" "New memory limit for $c" "" "New memory limit for $c, e.g. 512m or 2g:" "${ITEMS[@]}") || return
    size=${size,,}
    [[ $size =~ ^[0-9]+[mg]$ ]] || { ui_msg "Docker" "Write the size like 512m or 2g."; return; }
    run docker update --memory "$size" --memory-swap "$size" "$c" || return
    ui_msg "Docker" "$c is limited to $size.
Note: this lasts until the container is re-created. To keep it, put
mem_limit: $size  in docker-compose.yml (or --memory on docker run).
For an app of the Deploy menu use instead:
Deploy > Apps > Edit app > CPU and RAM limits"
}
