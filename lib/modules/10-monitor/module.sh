# shellcheck shell=bash
# =============================================================================
#  Live Status - see what the server is doing: CPU, RAM, swap, disk, network,
#  ports, services, processes
# =============================================================================

source_module_files "$(dirname "${BASH_SOURCE[0]}")"

monitor_menu() {
    local c ram avail
    while :; do
        ram=$(ram_kb); avail=$(avail_kb)
        c=$(UI_NOTAGS=1 ui_menu "Live Status" "Load $(load15) on $(cores) core(s)   RAM $(human_kb $(( ram - avail ))) / $(human_kb "$ram")   Disk / $(df -P / | awk 'NR == 2 {print $5}')
Failed services: $(failed_services | wc -l)   Logged in: $(who | wc -l)
Everything here only shows, unless the item says otherwise. Start with: Overview" \
            overview "Overview - CPU, RAM, disk, network on one screen (l = live)" \
            top      "Top processes - programs using the most CPU / memory" \
            kill     "Stop a process - pick a program and end it (asks first)" \
            ports    "Open ports - what listens, public or not, firewall rule" \
            services "Services - status, logs, restart, start at boot" \
            users    "Logged-in users - who is on now, disconnect a session" \
            htop     "htop - live process viewer (offers to install it)" \
            help     "Help - how to read these numbers") || return
        case $c in
            overview) overview_page ;;
            top)      top_processes ;;
            kill)     kill_process ;;
            ports)    ports_page ;;
            services) services_menu ;;
            users)    sessions_page ;;
            htop)     live_monitor ;;
            help)     monitor_help ;;
        esac
    done
}

monitor_help() {
    ui_text "Help: Live Status" <<'EOF'
CPU %
  How busy the processors are right now (all cores together).
  Short peaks to 100% are normal; staying above 80% = too busy.

LOAD  (1 / 5 / 15 minutes)
  How many programs want the CPU at the same time. Below the number
  of cores = fine. Above it = programs wait, the server feels slow.

RAM
  "free" here means AVAILABLE: truly free + cache that Linux gives
  back immediately. A server with little "free" but lots of cache is
  healthy - Linux uses spare RAM to speed up the disk.

SWAP
  Disk used as emergency memory. Some use is normal; if it keeps
  growing and the server is slow, RAM is too small (RAM Manager).

DISK
  Keep 15% free. A full disk breaks databases, logins and updates
  (Disk Manager > Free disk space).

PORTS
  public = reachable from the network. Every public port is a door:
  only keep the ones you need (Security > Firewall).

SERVICES
  Background programs (web server, database). "failed" = crashed or
  could not start: open it to read the log.
EOF
}

register_module "Live Status" "CPU, RAM, disk, ports, services" monitor_menu
