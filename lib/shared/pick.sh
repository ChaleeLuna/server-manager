# shellcheck shell=bash
# =============================================================================
#  lib/shared/pick.sh - questions answered from a list. The last item is always
#  "Type it myself"; with nothing to list it is a plain text box.
# =============================================================================

# choose <title> <text> <current> <text of the text box> [value description]...
#   prints the chosen or typed value (the caller checks it); 1 = cancelled. The cursor
#   starts on <current>, which is added when it is not in the list. Cancel in the text
#   box goes back to the list.
choose() {
    local title=$1 text=$2 cur=$3 ask=$4 items=() have="" c; shift 4
    (( $# )) || { ui_input "$title" "$ask" "$cur"; return; }
    while (( $# >= 2 )); do
        [[ $1 == "$cur" ]] && have=1
        items+=("$1" "$2"); shift 2
    done
    [[ -n $cur && -z $have ]] && items=("$cur" "as it is now" "${items[@]}")
    items+=("..." "Type it myself")
    while :; do
        c=$(UI_DEFAULT=$cur ui_menu "$title" "$text" "${items[@]}") || return 1
        [[ $c == "..." ]] || { printf '%s' "$c"; return 0; }
        c=$(ui_input "$title" "$ask" "$cur") && { printf '%s' "$c"; return 0; }
    done
}

# choose_num <title> <text> <current> <unit> <value>...  - values that share one description
choose_num() {
    local title=$1 text=$2 cur=$3 unit=$4 v items=(); shift 4
    for v in "$@"; do items+=("$v" "$unit"); done
    choose "$title" "$text" "$cur" "$text" "${items[@]}"
}

# choose_time <title> <text> <current> [text of the item "off"]  - HH:MM (or off)
choose_time() {
    local title=$1 text=$2 cur=$3 off=${4:-} h items=() t
    [[ -n $off ]] && items+=(off "$off")
    for h in {00..23}; do items+=("$h:00" ""); done
    while :; do
        t=$(choose "$title" "$text" "$cur" "Time as HH:MM (24 hours), e.g. 03:30:" "${items[@]}") || return 1
        [[ $t =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ || ( -n $off && $t == off ) ]] && { printf '%s' "$t"; return 0; }
        ui_msg "$title" "Use HH:MM, e.g. 03:30."
    done
}

# choose_ip <title> <text> [address to leave out]...  - from the failed SSH logins
choose_ip() {
    local title=$1 text=$2 n ip items=(); shift 2
    while read -r n ip; do
        [[ -n $ip && " $* " != *" $ip "* ]] && items+=("$ip" "$n failed SSH logins in 24 h")
    done < <(ssh_fail_ips | head -n 30)
    choose "$title" "Addresses with the most failed SSH logins first." "" "$text" "${items[@]}"
}
