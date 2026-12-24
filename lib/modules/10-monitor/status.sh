# shellcheck shell=bash
# =============================================================================
#  10-monitor/status.sh - top processes, stop a process, live monitor (htop)
#
# =============================================================================

top_processes() {
    _ps_rows() { # sort key
        ps -eo pid=,user=,pcpu=,pmem=,rss=,comm= --sort="-$1" | head -n 12 \
            | while read -r pid user cpu mem rss comm; do
                printf '%s\t%s\t%s%%\t%s%%\t%s\t%s\n' "$pid" "$user" "$cpu" "$mem" "$(human_kb "$rss")" "$comm"
            done
    }
    {
        echo "BY CPU (top 12)"
        { printf 'PID\tUSER\tCPU\tMEM\tRAM\tPROGRAM\n'; _ps_rows pcpu; } | table 6 14 | sed 's/^/  /'
        echo
        echo "BY MEMORY (top 12)"
        { printf 'PID\tUSER\tCPU\tMEM\tRAM\tPROGRAM\n'; _ps_rows rss; } | table 6 14 | sed 's/^/  /'
        echo
        echo "CPU % is per core: 200% = two full cores."
    } | ui_text "Top processes"
}

kill_process() {
    local items=() pid user cpu rss comm p
    while read -r pid user cpu rss comm; do
        [[ $pid == "$$" ]] && continue
        items+=("$pid" "$(printf '%-10s cpu %5s%%  ram %6s  %s' "$user" "$cpu" "$(human_kb "$rss")" "$comm")")
    done < <(ps -eo pid=,user=,pcpu=,rss=,comm= --sort=-pcpu | head -n 15)
    p=$(ui_menu "Stop a process" "Top 15 by CPU. A service started by systemd may simply restart -
use Services to stop those." "${items[@]}") || return
    comm=$(ps -o comm= -p "$p" 2>/dev/null) || { ui_msg "Stop" "Process $p has already ended."; return; }
    ui_yesno "Stop process" "Stop process $p ($comm)?
First asks it to exit nicely; forces it after 5 seconds." || return
    kill -TERM "$p" 2>/dev/null
    for _ in 1 2 3 4 5; do kill -0 "$p" 2>/dev/null || break; sleep 1; done
    kill -0 "$p" 2>/dev/null && kill -KILL "$p" 2>/dev/null
    log "OK   kill $p ($comm)"
    ui_msg "Stop" "Process $p ($comm) stopped."
}

live_monitor() {
    if ! command -v htop >/dev/null; then
        if [[ $(pkg_mgr) != none ]] && ui_yesno "Live monitor" "htop (a friendly live monitor) is not installed.
Install it now? (No = use the basic 'top')"; then
            run_visible "Installing htop" bash -c "$( [[ $(pkg_mgr) == apt ]] && echo 'apt-get install -y htop' || echo 'dnf install -y htop')"
        fi
    fi
    [[ $UI != plain ]] && clear
    if command -v htop >/dev/null; then
        echo "htop: F6 = sort, F9 = stop a process, q = quit"; sleep 1
        htop </dev/tty >/dev/tty
    else
        echo "top: P = sort by CPU, M = sort by memory, q = quit"; sleep 1
        top </dev/tty >/dev/tty
    fi
}

# Everyone logged in (SSH and console): see, and disconnect a session
sessions_page() {
    local items=() t u f s c mine
    mine=$(tty 2>/dev/null | sed 's|/dev/||')
    while read -r u t f s; do
        items+=("$t" "$(printf '%-12s from %-18s since %s%s' "$u" "$f" "$s" "$([[ $t == "$mine" ]] && echo '  (YOU)')")")
    done < <(who | awk '{from = "console"; if ($NF ~ /^\(/) {from = $NF; gsub(/[()]/, "", from)}
                         t = "?"; for (i = 3; i <= NF; i++) if ($i ~ /^[0-9]?[0-9]:[0-9][0-9]$/) t = $(i - 1) " " $i
                         print $1, $2, from, t}')
    (( ${#items[@]} )) || { ui_msg "Logged-in users" "Nobody is logged in right now."; return; }
    c=$(ui_menu "Logged-in users" "$(( ${#items[@]} / 2 )) session(s). Choose one to disconnect it, Esc = back.
To stop everything a user runs: User Management > Access control > Kill sessions." "${items[@]}") || return
    [[ $c == "$mine" ]] && { ui_msg "Logged-in users" "That is your own session."; return; }
    ui_yesno "Disconnect" "Disconnect session $c now? Unsaved work in it is lost." || return
    pkill -KILL -t "$c" && log "OK   disconnected $c" && ui_msg "Logged-in users" "Session $c disconnected."
}
