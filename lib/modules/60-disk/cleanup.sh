# shellcheck shell=bash
# =============================================================================
#  60-disk/cleanup.sh - free disk space safely. Shows how much each item
#  frees before doing anything; only removes caches, old logs and leftovers.
# =============================================================================

_du_kb() { du -sxk "$@" 2>/dev/null | awk '{s += $1} END {print s + 0}'; }
_root_free_kb() { df -Pk / | awk 'NR == 2 {print $4}'; }

cleanup_menu() {
    local items=() sel kb n before after pm
    pm=$(pkg_mgr)
    ui_info "Free disk space" "Measuring what can be cleaned..."

    case $pm in
        apt) kb=$(_du_kb /var/cache/apt/archives)
             items+=(pkgcache "Downloaded package files      $(human_kb "$kb")" ON)
             n=$(apt-get -s autoremove 2>/dev/null | grep -c '^Remv')
             (( n > 0 )) && items+=(autoremove "Unused packages + old kernels  $n package(s)" ON) ;;
        dnf) kb=$(_du_kb /var/cache/dnf)
             items+=(pkgcache "Package cache                 $(human_kb "$kb")" ON)
             items+=(autoremove "Unused packages (dnf autoremove)" ON) ;;
    esac

    if has_systemd; then
        items+=(journal "System logs: shrink to 200 MB  (now $(journal_usage))" ON)
    fi
    kb=$(find /var/log -type f \( -name '*.gz' -o -name '*.[0-9]' -o -name '*.old' \) -print0 2>/dev/null | du -ck --files0-from=- 2>/dev/null | tail -n1 | cut -f1)
    (( ${kb:-0} > 0 )) && items+=(oldlogs "Old rotated logs (*.gz, *.1)   $(human_kb "$kb")" ON)

    kb=$(find /tmp /var/tmp -xdev -type f -atime +10 -print0 2>/dev/null | du -ck --files0-from=- 2>/dev/null | tail -n1 | cut -f1)
    (( ${kb:-0} > 0 )) && items+=(tmp "Temp files unused 10+ days     $(human_kb "$kb")" ON)

    kb=$(_du_kb /var/lib/systemd/coredump)
    (( kb > 0 )) && items+=(coredump "Crash dumps                    $(human_kb "$kb")" ON)

    if command -v snap >/dev/null; then
        n=$(snap list --all 2>/dev/null | awk '/disabled/' | wc -l)
        (( n > 0 )) && items+=(snap "Old snap versions              $n" ON)
    fi
    if command -v docker >/dev/null && docker info >/dev/null 2>&1; then
        items+=(docker "Docker: stopped containers, unused images, build cache" OFF)
    fi

    if (( ${#items[@]} == 0 )); then
        ui_msg "Free disk space" "Nothing to clean - the server is already tidy."; return
    fi
    sel=$(ui_checklist "Free disk space" "Free on /: $(human_kb "$(_root_free_kb)")
Tick what to remove (all safe; docker is off by default). Enter = clean." "${items[@]}") || return
    [[ -n $sel ]] || return

    before=$(_root_free_kb)
    [[ $UI != plain ]] && clear
    echo "==== Cleaning ===="
    local s
    for s in $sel; do
        echo; echo "--- $s"
        case $s in
            pkgcache)   [[ $pm == apt ]] && apt-get clean; [[ $pm == dnf ]] && dnf clean all ;;
            autoremove) if [[ $pm == apt ]]; then DEBIAN_FRONTEND=noninteractive apt-get -y autoremove --purge
                        else dnf -y autoremove; fi ;;
            journal)    journalctl --vacuum-size=200M ;;
            oldlogs)    find /var/log -type f \( -name '*.gz' -o -name '*.[0-9]' -o -name '*.old' \) -print -delete | tail -n 5 ;;
            tmp)        find /tmp /var/tmp -xdev -type f -atime +10 -delete ;;
            coredump)   rm -rf /var/lib/systemd/coredump/* ;;
            snap)       snap list --all | awk '/disabled/ {print $1, $3}' | while read -r name rev; do snap remove "$name" --revision="$rev"; done ;;
            docker)     docker system prune -f ;;
        esac
        log "OK   cleanup $s"
    done
    after=$(_root_free_kb)
    echo
    echo "Freed on /: $(human_kb $(( after > before ? after - before : 0 )))   (free now: $(human_kb "$after"))"
    read -rp "Press Enter to continue..." _ </dev/tty
}
