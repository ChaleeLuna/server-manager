# shellcheck shell=bash
# =============================================================================
#  RAM Manager - memory status, memory limits per app, swap, OOM kills
# =============================================================================

source_module_files "$(dirname "${BASH_SOURCE[0]}")"

ram_menu() {
    local c total avail
    while :; do
        total=$(ram_kb); avail=$(avail_kb)
        c=$(UI_NOTAGS=1 ui_menu "RAM Manager" "RAM $(bar $(( (total - avail) * 100 / total )) 12) $(human_kb $(( total - avail ))) of $(human_kb "$total") used, $(human_kb "$avail") available
Swap: $( (( $(swap_kb) )) && human_kb "$(swap_kb)" || echo none)" \
            status  "Memory status - which programs use the RAM (only shows)" \
            limits  "Memory limits - cap the RAM one app can use" \
            swap    "Swap - create, resize or remove, swappiness" \
            oom     "Out-of-memory kills - programs stopped for lack of RAM" \
            help    "Help - what the numbers mean") || return
        case $c in
            status) ram_status ;;
            limits) limits_menu ;;
            swap)   swap_menu ;;
            oom)    opt_show_oom ;;
            help)   ram_help ;;
        esac
    done
}

ram_help() {
    ui_text "Help: RAM" <<'EOF'
USED, CACHE, AVAILABLE
  Linux uses idle RAM as cache for files - it looks "full" but the
  cache is given back instantly. The number that matters is
  AVAILABLE. Under 10% for a long time = the server needs more RAM.

SWAP
  Disk space used as emergency RAM. Much slower than RAM, but
  without it Linux kills programs (OOM kill) when RAM runs out.
  1-4 GB swap file + swappiness 10 is right for most servers.

MEMORY LIMIT PER APP
  Stops one program (a leaky app, a database) from taking all RAM
  and freezing the whole server. On limit the program is slowed
  (at 90%) and then restarted by the kernel - only that program.
  Set it well above normal use. Stored by systemd, survives reboot.
  Docker: the limit lasts until the container is re-created; put
  mem_limit in docker-compose.yml to keep it.

PROGRAMS KILLED (OOM)
  If you see kills there: add swap, set limits on the greedy
  program, or add RAM.
EOF
}

register_module "RAM Manager" "memory, app limits, swap" ram_menu
