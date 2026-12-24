# shellcheck shell=bash
# =============================================================================
#  70-ram/swap.sh - swap file: status, create, resize, remove, swappiness
# =============================================================================

SWAP_FILE=/swapfile

swap_size_mb() {
    local ram_mb=$(( $(ram_kb) / 1024 ))
    if (( ram_mb < 2048 )); then echo 2048; else echo 4096; fi
}

# Used by Optimization > check: create the recommended size
opt_fix_swap() {
    [[ -e $SWAP_FILE ]] && { ui_msg "Swap" "$SWAP_FILE already exists but is not in use. Check it by hand:  swapon --show"; return; }
    swap_create "$(swap_size_mb)" && swap_offer_swappiness
}

swap_offer_swappiness() {
    local v; v=$(sysctl -n vm.swappiness 2>/dev/null)
    (( ${v:-60} <= 10 )) && return 0
    if ui_yesno "Swap" "Also set swappiness to 10 (recommended for servers)?
Then swap is used only when RAM is really full."; then
        opt_sysctl_undo swappiness quiet 2>/dev/null
        opt_sysctl_apply swappiness "swap only when needed" vm.swappiness=10 vm.vfs_cache_pressure=50
    fi
}

# swap_create <MB>  - creates $SWAP_FILE, turns it on, adds it to /etc/fstab
swap_create() {
    local size="$1" fs free_mb
    fs=$(findmnt -no FSTYPE / 2>/dev/null)
    if [[ $fs == btrfs ]]; then
        ui_msg "Swap" "The disk uses btrfs, which needs a special swap file:
  btrfs filesystem mkswapfile --size ${size}m $SWAP_FILE
  swapon $SWAP_FILE
Do it by hand - this tool does not handle btrfs."; return 1
    fi
    free_mb=$(( $(df -Pk / | awk 'NR == 2 {print $4}') / 1024 ))
    if (( free_mb < size + 1024 )); then
        ui_msg "Swap" "Not enough free disk space: ${size} MB swap needs at least $(( size + 1024 )) MB free, only ${free_mb} MB free.
Free some space first (Disk Manager) or pick a smaller size."; return 1
    fi
    ui_info "Swap" "Creating a ${size} MB swap file..."
    if ! { fallocate -l "${size}M" "$SWAP_FILE" 2>/dev/null || dd if=/dev/zero of="$SWAP_FILE" bs=1M count="$size" status=none; }; then
        rm -f "$SWAP_FILE"; ui_msg "Swap" "Could not create $SWAP_FILE."; return 1
    fi
    chmod 600 "$SWAP_FILE"
    if ! run mkswap "$SWAP_FILE" || ! run swapon "$SWAP_FILE"; then rm -f "$SWAP_FILE"; return 1; fi
    grep -q "^$SWAP_FILE " /etc/fstab || echo "$SWAP_FILE none swap sw 0 0" >>/etc/fstab
    opt_mark swap "created $SWAP_FILE (${size} MB) + /etc/fstab entry"
    log "swap: created $SWAP_FILE ${size} MB"
    ui_msg "Swap" "Swap of ${size} MB is on and stays on after reboot."
}

# Can we turn off <kb> of used swap? Needs that much free RAM (+256 MB margin)
_swap_off_safe() {
    local used_kb="$1"
    (( used_kb + 262144 < $(avail_kb) ))
}

swap_remove() {
    local used
    swapon --show=NAME --noheadings 2>/dev/null | grep -qx "$SWAP_FILE" || [[ -e $SWAP_FILE ]] \
        || { ui_msg "Remove swap" "There is no $SWAP_FILE to remove.
(Swap on a partition is not handled here - see /etc/fstab.)"; return 1; }
    used=$(swapon --show=NAME,USED --bytes --noheadings 2>/dev/null | awk -v f="$SWAP_FILE" '$1 == f {print int($2 / 1024)}')
    if ! _swap_off_safe "${used:-0}"; then
        ui_msg "Remove swap" "Not safe now: $(human_kb "${used:-0}") of swap is in use and there is not enough free RAM to take it back ($(human_kb "$(avail_kb)") available).
Programs could be killed. Try again when the server is less busy."; return 1
    fi
    ui_info "Swap" "Turning swap off (moving $(human_kb "${used:-0}") back to RAM)..."
    swapoff "$SWAP_FILE" 2>/dev/null
    sed -i "\|^$SWAP_FILE |d" /etc/fstab
    rm -f "$SWAP_FILE"
    opt_unmark swap
    log "swap: removed $SWAP_FILE"
}

swap_menu() {
    local c sw have
    while :; do
        sw=$(swap_kb)
        if (( sw )); then have=" (you already have swap)"; else have=""; fi
        c=$(UI_NOTAGS=1 ui_menu "Swap" "Swap = disk space used as emergency RAM. Slow, but it stops programs
from being killed when RAM is full.
Now: $( (( sw )) && echo "$(human_kb "$sw") swap, $(human_kb $(( sw - $(swapfree_kb) ))) used" || echo "no swap")   swappiness: $(sysctl -n vm.swappiness 2>/dev/null)" \
            status   "Details - swap files, size and use (only shows)" \
            create   "Create swap file - asks the size$have" \
            resize   "Resize swap file - choose a new size" \
            remove   "Remove swap file - turn it off and delete it" \
            swappy   "Swappiness - how early swap is used") || return
        case $c in
            status) swap_status ;;
            create)
                [[ -e $SWAP_FILE ]] && { ui_msg "Swap" "$SWAP_FILE already exists - use Resize swap file."; continue; }
                local mb; mb=$(_swap_pick_size) || continue
                swap_create "$mb" && swap_offer_swappiness ;;
            resize)
                [[ -e $SWAP_FILE ]] || { ui_msg "Swap" "No $SWAP_FILE yet - use Create."; continue; }
                local mb; mb=$(_swap_pick_size) || continue
                ui_yesno "Swap" "Replace $SWAP_FILE with a new ${mb} MB file?
Swap is off for a moment while it is rebuilt." || continue
                swap_remove && swap_create "$mb" ;;
            remove)
                ui_yesno "Remove swap" "Remove $SWAP_FILE?
Without swap, programs are killed when RAM is full." && swap_remove \
                    && ui_msg "Remove swap" "Swap removed." ;;
            swappy) swappiness_menu ;;
        esac
    done
}

_swap_pick_size() {
    local rec; rec=$(swap_size_mb)
    UI_NOTAGS=1 ui_menu "Swap size" "RAM: $(human_kb "$(ram_kb)")   Free disk on /: $(human_kb "$(df -Pk / | awk 'NR == 2 {print $4}')")
Recommended: $rec MB." \
        1024 "1 GB" 2048 "2 GB$( [[ $rec == 2048 ]] && echo "  (recommended)")" \
        4096 "4 GB$( [[ $rec == 4096 ]] && echo "  (recommended)")" 8192 "8 GB"
}

swap_status() {
    {
        echo "SWAP IN USE"
        swapon --show 2>/dev/null | sed 's/^/  /' | or_none "no swap"
        echo
        echo "Swappiness: $(sysctl -n vm.swappiness 2>/dev/null)   (0-100, lower = use swap later)"
        echo "In /etc/fstab (turned on at boot):"
        grep -E '^[^#].*\sswap\s' /etc/fstab 2>/dev/null | sed 's/^/  /' | or_none "nothing"
        echo
        echo "TOP PROGRAMS IN SWAP"
        for f in /proc/[0-9]*/status; do
            awk '/^Name:/ {n=$2} /^VmSwap:/ {if ($2 > 0) print $2, n}' "$f" 2>/dev/null
        done | sort -rn | head -n 10 | while read -r kb n; do printf '  %-10s %s\n' "$(human_kb "$kb")" "$n"; done \
            | or_none "none"
        echo
        echo "Some swap in use is normal. Swap used AND RAM full = add RAM."
    } | ui_text "Swap"
}

swappiness_menu() {
    local c
    c=$(UI_NOTAGS=1 ui_menu "Swappiness" "Now: $(sysctl -n vm.swappiness 2>/dev/null). How early Linux moves idle memory to swap." \
        10 "10 - servers (recommended): swap only when RAM is nearly full" \
        30 "30 - middle" \
        60 "60 - Linux default: swaps quite early") || return
    opt_sysctl_undo swappiness quiet 2>/dev/null
    if [[ $c != 60 ]]; then
        opt_sysctl_apply swappiness "swappiness $c" vm.swappiness="$c" vm.vfs_cache_pressure=50
    fi
    ui_msg "Swappiness" "Swappiness is now $(sysctl -n vm.swappiness 2>/dev/null) (kept after reboot)."
}
