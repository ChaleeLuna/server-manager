# shellcheck shell=bash
# =============================================================================
#  80-optimize/check.sh - Optimization check: finds what slows the server down or
#  makes it unstable, explains it, and fixes it (every fix can be undone).
# =============================================================================

OPT_IDS=(); OPT_LEVELS=(); OPT_TITLES=()
opt_add() { OPT_IDS+=("$1"); OPT_LEVELS+=("$2"); OPT_TITLES+=("$3"); }

opt_scan() {
    OPT_IDS=(); OPT_LEVELS=(); OPT_TITLES=()
    local ram swap c v n worst wmnt l

    # --- resources -------------------------------------------------------------
    read -r worst wmnt < <(disk_usage_list | sort -rn | head -n1)
    if   (( ${worst:-0} >= 95 )); then opt_add disk CRIT "Disk almost full: $wmnt ${worst}% used"
    elif (( ${worst:-0} >= 85 )); then opt_add disk WARN "Disk getting full: $wmnt ${worst}% used"
    else opt_add disk OK "Disk space ok (fullest: $wmnt ${worst:-0}%)"; fi

    read -r worst wmnt < <(inode_usage_list | sort -rn | head -n1)
    (( ${worst:-0} >= 85 )) && opt_add inodes WARN "Too many small files on $wmnt (${worst}% of inodes)"

    ram=$(ram_kb); swap=$(swap_kb); c=$(cores)
    v=$(( $(avail_kb) * 100 / ram ))
    if (( v < 10 )); then opt_add memory WARN "Low memory: only ${v}% available"
    else opt_add memory OK "Memory ok (${v}% available)"; fi

    l=$(load15)
    if awk -v l="$l" -v c="$c" 'BEGIN {exit !(l > c)}'; then opt_add load WARN "Overloaded: load $l on $c core(s)"
    else opt_add load OK "CPU load ok ($l on $c core(s))"; fi

    n=$(oom_events)
    if (( n > 0 )); then opt_add oom WARN "$n program(s) killed for lack of memory (7 days)"
    else opt_add oom OK "No out-of-memory kills in the last 7 days"; fi

    l=$(failed_services | xargs)
    if [[ -n $l ]]; then opt_add failed WARN "Failed services: $l"
    elif has_systemd; then opt_add failed OK "No failed services"; fi


    # --- kernel tuning ---------------------------------------------------------------
    if in_container; then
        opt_add kernel INFO "Container: memory/kernel tuning is done on the host"
    else
        if (( swap == 0 )); then
            if (( ram > 32 * 1024 * 1024 )); then opt_add swap INFO "No swap (ok with this much RAM)"
            else opt_add swap WARN "No swap - when RAM is full, programs get killed"; fi
        else
            opt_add swap OK "Swap: $(human_kb "$swap")"
        fi

        v=$(sysctl -n vm.swappiness 2>/dev/null)
        if (( swap > 0 && ${v:-0} > 10 )); then opt_add swappiness WARN "vm.swappiness=$v - swaps too early for a server"
        elif (( swap > 0 )); then opt_add swappiness OK "Swap is used only when needed (swappiness $v)"; fi

        v=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)
        if [[ $v == bbr ]]; then opt_add bbr OK "TCP uses BBR (fast over the internet)"
        elif bbr_available; then opt_add bbr WARN "TCP uses '$v' - BBR is faster for remote users"
        else opt_add bbr INFO "BBR is not available in this kernel"; fi

        v=$(sysctl -n net.core.somaxconn 2>/dev/null)
        if (( ${v:-0} < 4096 )); then opt_add conn WARN "Connection queue is small (somaxconn=$v)"
        else opt_add conn OK "Connection queues are large enough"; fi

        v=$(sysctl -n kernel.panic 2>/dev/null)
        if [[ ${v:-0} == 0 ]]; then opt_add panic WARN "Server stays frozen after a kernel crash"
        else opt_add panic OK "Auto-reboot $v s after a kernel crash"; fi

        v=$(sysctl -n fs.inotify.max_user_watches 2>/dev/null)
        if (( ${v:-0} < 524288 )); then opt_add inotify INFO "File-watch limit is low ($v) - matters for Node/IDE/Docker"
        else opt_add inotify OK "File-watch limit ok ($v)"; fi

        if has_systemd; then
            v=$(systemctl show -p DefaultLimitNOFILESoft --value 2>/dev/null)
            if [[ $v =~ ^[0-9]+$ ]] && (( v < 65535 )); then opt_add nofile INFO "Services may open only $v files - low for busy web/DB"
            else opt_add nofile OK "Open-file limit for services is high"; fi
        fi

        if has_ssd && has_systemd; then
            if systemctl is-enabled fstrim.timer >/dev/null 2>&1; then opt_add trim OK "SSD TRIM runs weekly"
            else opt_add trim WARN "SSD TRIM is off - SSD gets slower over time"; fi
        fi
    fi

    # --- system ------------------------------------------------------------------------
    if has_systemd; then
        if journal_limited; then opt_add journal OK "Log size is limited (now $(journal_usage))"
        else opt_add journal WARN "Logs can grow to 4 GB (now $(journal_usage))"; fi

        v=$(timedatectl show -p NTPSynchronized --value 2>/dev/null)
        if [[ $v == yes ]]; then opt_add time OK "Clock is synchronized"
        else opt_add time WARN "Clock is not synchronized (logs, TLS, cron go wrong)"; fi
    fi

}

opt_issue_count() {
    local n=0 l
    for l in "${OPT_LEVELS[@]}"; do [[ $l == CRIT || $l == WARN ]] && (( n++ )); done
    echo "$n"
}

bbr_available() {
    grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null \
        || modinfo tcp_bbr >/dev/null 2>&1
}
journal_usage() { journalctl --disk-usage 2>/dev/null | grep -oE '[0-9.]+[KMGT]?B?' | head -n1; }
journal_limited() {
    grep -hsE '^[[:space:]]*SystemMaxUse=' /etc/systemd/journald.conf /etc/systemd/journald.conf.d/*.conf >/dev/null
}

# --- menu ------------------------------------------------------------------------------
optimize_check_menu() {
    local c i lvl items n text
    while :; do
        ui_info "Optimization check" "Checking the server..."
        opt_scan
        items=()
        for lvl in CRIT WARN INFO OK; do
            for i in "${!OPT_IDS[@]}"; do
                [[ ${OPT_LEVELS[i]} == "$lvl" ]] && items+=("${OPT_IDS[i]}" "$(level_mark "$lvl") ${OPT_TITLES[i]}")
            done
        done
        n=$(opt_issue_count)
        if (( n )); then text="$n thing(s) to improve. Pick one to see why it matters and fix it."
        else text="All good - nothing to improve right now."; fi
        c=$(UI_NOTAGS=1 ui_menu "Optimization check" "$text
[!!] fix now   [!] recommended   [i] info / optional   [ok] fine" "${items[@]}") || return
        opt_detail "$c"
    done
}

opt_detail() {
    local id="$1" i lvl="" title="" action
    for i in "${!OPT_IDS[@]}"; do
        [[ ${OPT_IDS[i]} == "$id" ]] && { lvl=${OPT_LEVELS[i]}; title=${OPT_TITLES[i]}; }
    done
    { echo "$(level_mark "$lvl") $title"; echo; opt_explain "$id"; } | ui_text "Optimize: $id"
    if [[ $lvl == OK ]]; then
        opt_is_applied "$id" && ui_yesno "Undo" "This was changed by this tool. Undo it?" && opt_undo "$id"
        return
    fi
    action=$(opt_fix_label "$id") || return
    ui_yesno "Fix: $id" "$action

Do it now? (can be undone later)" && opt_fix "$id"
}

opt_fix_label() {
    case $1 in
        disk|inodes) echo "Open Disk Manager > Free disk space." ;;
        memory|load) echo "Show the programs using the most CPU / memory." ;;
        oom)         echo "Show which programs were killed." ;;
        failed)      echo "Open the failed services to see their logs and restart them." ;;
        swap)        echo "Create a swap file of $(swap_size_mb) MB at /swapfile (RAM Manager > Swap)." ;;
        swappiness)  echo "Set vm.swappiness=10 and vm.vfs_cache_pressure=50." ;;
        bbr)         echo "Turn on BBR congestion control with the fq queue." ;;
        conn)        echo "Raise connection queues: somaxconn 4096, SYN backlog 8192." ;;
        panic)       echo "Reboot automatically 10 seconds after a kernel crash." ;;
        inotify)     echo "Raise the file-watch limit to 524288." ;;
        nofile)      echo "Allow 65535 open files per process (services + users)." ;;
        trim)        echo "Enable the weekly SSD TRIM timer (fstrim.timer)." ;;
        journal)     echo "Limit system logs to 500 MB and shrink them now." ;;
        time)        echo "Turn on automatic clock synchronization (NTP)." ;;
        *)           return 1 ;;
    esac
}

opt_fix() {
    case $1 in
        disk|inodes) cleanup_menu ;;
        memory|load) top_processes ;;
        oom)         opt_show_oom ;;
        failed)      services_list failed ;;
        swap)        opt_fix_swap ;;
        swappiness)  opt_sysctl_apply swappiness "swap only when needed" vm.swappiness=10 vm.vfs_cache_pressure=50 \
                         && ui_msg "Done" "Swap is now used only when RAM is really needed." ;;
        bbr)         opt_fix_bbr ;;
        conn)        opt_sysctl_apply conn "bigger connection queues" net.core.somaxconn=4096 \
                         net.ipv4.tcp_max_syn_backlog=8192 net.core.netdev_max_backlog=16384 \
                         && ui_msg "Done" "Connection queues raised. Web servers (nginx etc.) use it after a restart." ;;
        panic)       opt_sysctl_apply panic "auto-reboot after kernel crash" kernel.panic=10 \
                         && ui_msg "Done" "The server now reboots itself 10 s after a kernel crash." ;;
        inotify)     opt_sysctl_apply inotify "higher file-watch limit" fs.inotify.max_user_watches=524288 \
                         fs.inotify.max_user_instances=1024 && ui_msg "Done" "File-watch limit raised." ;;
        nofile)      opt_fix_nofile ;;
        trim)        run systemctl enable --now fstrim.timer && opt_mark trim "enabled fstrim.timer" \
                         && ui_msg "Done" "SSD TRIM runs weekly (next: $(systemctl show -p NextElapseUSecRealtime --value fstrim.timer 2>/dev/null))." ;;
        journal)     opt_fix_journal ;;
        time)        opt_fix_time ;;
    esac
}

# --- fixes -------------------------------------------------------------------------------

opt_fix_bbr() {
    modprobe tcp_bbr 2>/dev/null
    grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null \
        || { ui_msg "BBR" "This kernel cannot load BBR (needs Linux 4.9+ with tcp_bbr)."; return; }
    echo tcp_bbr >/etc/modules-load.d/server-manager-bbr.conf
    opt_sysctl_apply bbr "BBR congestion control" net.core.default_qdisc=fq net.ipv4.tcp_congestion_control=bbr \
        && ui_msg "Done" "BBR is on for new connections: $(sysctl -n net.ipv4.tcp_congestion_control)."
}

opt_fix_nofile() {
    cat >/etc/security/limits.d/90-server-manager.conf <<'EOF'
# Managed by server-manager (nofile) - more open files for users
*    soft nofile 65535
*    hard nofile 524288
root soft nofile 65535
root hard nofile 524288
EOF
    mkdir -p /etc/systemd/system.conf.d
    printf '# Managed by server-manager (nofile)\n[Manager]\nDefaultLimitNOFILE=65535:524288\n' \
        >/etc/systemd/system.conf.d/90-server-manager.conf
    systemctl daemon-reexec 2>/dev/null
    opt_mark nofile "open files 65535 (limits.d + systemd system.conf.d)"
    ui_msg "Done" "Open-file limit raised to 65535.
Services get it when they restart; users at their next login."
}

opt_fix_journal() {
    mkdir -p /etc/systemd/journald.conf.d
    printf '# Managed by server-manager (journal)\n[Journal]\nSystemMaxUse=500M\nSystemKeepFree=1G\n' \
        >/etc/systemd/journald.conf.d/90-server-manager.conf
    systemctl restart systemd-journald
    journalctl --vacuum-size=500M >/dev/null 2>&1
    opt_mark journal "journald SystemMaxUse=500M"
    ui_msg "Done" "System logs are limited to 500 MB (now $(journal_usage))."
}

opt_fix_time() {
    if ! grep -qE '^(systemd-timesyncd|chronyd|chrony|ntp|ntpd)\.service' <<<"$(systemctl list-unit-files 2>/dev/null)"; then
        case $(pkg_mgr) in
            apt) run_visible "Installing time sync" apt-get install -y systemd-timesyncd ;;
            dnf) run_visible "Installing time sync" dnf install -y chrony ;;
        esac
        systemctl enable --now chronyd 2>/dev/null
    fi
    run timedatectl set-ntp true || return
    opt_mark time "timedatectl set-ntp true"
    sleep 3
    ui_msg "Clock" "Automatic time sync is on.
$(timedatectl 2>/dev/null | grep -E 'Local time|synchronized|NTP service')"
}

# --- changes made / undo ---------------------------------------------------------------
changes_menu() {
    local items=() f id c
    for f in "$OPT_DIR"/*.applied; do
        [[ -f $f ]] || continue
        id=$(basename "$f" .applied)
        items+=("$id" "$(head -n1 "$f")")
    done
    if (( ${#items[@]} == 0 )); then
        ui_msg "Changes made" "This tool has not changed any server settings yet."; return
    fi
    c=$(ui_menu "Changes made" "Settings changed by this tool. Pick one to see it or undo it." "${items[@]}") || return
    ui_yesno "Undo: $c" "$(cat "$OPT_DIR/$c.applied")

Undo this change?" && opt_undo "$c"
}

opt_undo() {
    case $1 in
        swappiness|conn|panic|inotify) opt_sysctl_undo "$1" ;;
        bbr)    opt_sysctl_undo bbr; rm -f /etc/modules-load.d/server-manager-bbr.conf ;;
        swap)   swapoff /swapfile 2>/dev/null; sed -i '\|^/swapfile |d' /etc/fstab; rm -f /swapfile; opt_unmark swap ;;
        nofile) rm -f /etc/security/limits.d/90-server-manager.conf /etc/systemd/system.conf.d/90-server-manager.conf
                systemctl daemon-reexec 2>/dev/null; opt_unmark nofile ;;
        journal) rm -f /etc/systemd/journald.conf.d/90-server-manager.conf
                 systemctl restart systemd-journald 2>/dev/null; opt_unmark journal ;;
        trim)   systemctl disable --now fstrim.timer 2>/dev/null; opt_unmark trim ;;
        time)   timedatectl set-ntp false 2>/dev/null; opt_unmark time ;;
        *)  # modules can provide undo_<id> for their own changes
            declare -F "undo_$1" >/dev/null || { ui_msg "Undo" "No undo available for '$1'."; return; }
            "undo_$1" || return ;;
    esac
    log "UNDO $1"
    ui_msg "Undo" "'$1' was undone."
}
