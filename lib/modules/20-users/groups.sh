# shellcheck shell=bash
# =============================================================================
#  users/groups.sh - list, create, delete, rename groups and their members
# =============================================================================

group_menu() {
    local c g v
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "Groups" "A group is a set of users that share the same rights.
Add a user to a group to give them what the group can do." \
            list    "List groups - every group with its members (only shows)" \
            guide   "Group guide - what every group on this server is" \
            add     "Create a group - a new, empty group" \
            delete  "Delete a group - remove it (its users stay)" \
            rename  "Rename a group - same members, new name" \
            members "Choose members - tick the users of a group" \
            addm    "Add a member - put one user in a group" \
            delm    "Remove a member - take one user out of a group" \
            view    "View a group - its members and what it is for (only shows)" \
            help    "Help - primary vs extra groups") || return
        case $c in
            list)    group_list ;;
            guide)   group_guide ;;
            add)     group_add ;;
            delete)  g=$(pick_group "Delete group") && group_delete "$g" ;;
            rename)  g=$(pick_group "Rename group") && group_rename "$g" ;;
            members) g=$(pick_group "Choose members") && group_set_members "$g" ;;
            addm)    g=$(pick_group "Add member to") && v=$(FILTER_GROUP=$g pick_user "Add to $g" f_not_in_group "Every user is already in '$g'.") \
                         && run gpasswd -a "$v" "$g" && ui_msg "Group" "'$v' added to '$g'. Applies at next login." ;;
            delm)    g=$(pick_group "Remove member from") && v=$(group_pick_member "$g") \
                         && run gpasswd -d "$v" "$g" && ui_msg "Group" "'$v' removed from '$g'." ;;
            view)    g=$(pick_group "View group") && group_view "$g" ;;
            help)    help_groups ;;
        esac
    done
}

# filter for pick_user: user is not yet a member of $FILTER_GROUP
f_not_in_group() { ! id -nG "$1" 2>/dev/null | tr ' ' '\n' | grep -qx "$FILTER_GROUP"; }

group_list() {
    {
        {
            printf 'GROUP\tGID\tMEMBERS\tWHAT IT IS\n'
            local name gid members
            while IFS=: read -r name _ gid members; do
                group_visible "$name" "$gid" || continue
                printf '%s\t%s\t%s\t%s\n' "$name" "$gid" "${members:--}" "$(group_desc "$name" "$gid")"
            done < <(getent group | sort -t: -k3 -n)
        } | table "3,4" 18
        echo
        echo "MEMBERS = extra members only. A user's own primary group is shown in Users."
        (( SHOW_SYSTEM )) || echo "System groups are hidden (User Management > Show system accounts, or Group guide)."
    } | ui_text "Groups"
}

# Every group on the server with an explanation
group_guide() {
    {
        echo "Every group on this server and what it is used for."
        echo "ADMIN = gives root rights.  (= root-equivalent!) = treat like giving sudo."
        echo
        {
            printf 'GROUP\tGID\tWHAT IT IS\tMEMBERS\n'
            local name gid members
            while IFS=: read -r name _ gid members; do
                printf '%s\t%s\t%s\t%s\n' "$name" "$gid" "$(group_desc "$name" "$gid")" "${members:--}"
            done < <(getent group | sort -t: -k3 -n)
        } | table "3,4" 18
    } | ui_text "Group guide"
}

group_add() {
    local g gid args=()
    while :; do
        g=$(ui_input "Create group" "Group name (lowercase). Example: developers, webteam:") || return
        valid_name "$g"   || { ui_msg "Create group" "Invalid name '$g'."; continue; }
        group_exists "$g" && { ui_msg "Create group" "'$g' already exists."; continue; }
        break
    done
    gid=$(ui_input "Create group" "Group ID number. Leave empty to choose automatically (recommended):") || return
    if [[ -n $gid ]]; then
        [[ $gid =~ ^[0-9]+$ ]] || { ui_msg "Create group" "GID must be a number."; return; }
        args+=(-g "$gid")
    fi
    run groupadd "${args[@]}" "$g" || return
    ui_yesno "Create group" "Group '$g' created. Add members now?" && group_set_members "$g"
}

group_rename() { # group
    local g="$1" v
    v=$(ui_input "Rename group" "New name for '$g':") || return
    if ! valid_name "$v" || group_exists "$v"; then
        ui_msg "Rename" "Invalid or existing name '$v'."; return
    fi
    run groupmod -n "$v" "$g" && ui_msg "Rename" "Group '$g' renamed to '$v'."
}

group_delete() { # group
    local g="$1" gid users
    gid=$(getent group "$g" | cut -d: -f3)
    users=$(getent passwd | awk -F: -v gid="$gid" '$4 == gid {print $1}' | tr '\n' ' ')
    if [[ -n $users ]]; then
        ui_msg "Delete group" "Cannot delete '$g': it is the primary group of: $users"; return
    fi
    if [[ $g =~ ^(root|sudo|wheel|admin|adm|users|nogroup)$ ]] || (( gid < $(uid_min) )); then
        ui_yesno "Delete group" "'$g' is a SYSTEM group ($(group_desc "$g" "$gid")).
Deleting it can break services. Delete anyway?" || return
    fi
    ui_yesno "Delete group" "Delete group '$g'?" && run groupdel "$g" && ui_msg "Delete group" "'$g' deleted."
}

group_set_members() { # group
    local g="$1" items=() members name uid sel list=() shown=" " m cur=()
    members=$(getent group "$g" | cut -d: -f4)
    while IFS='|' read -r name uid _; do
        items+=("$name" "uid $uid  $(user_flags "$name")" "$( [[ ",$members," == *",$name,"* ]] && echo ON || echo OFF )")
        shown+="$name "
    done < <(collect_users)
    (( ${#items[@]} )) || { ui_msg "Members" "No users to choose from."; return; }
    sel=$(ui_checklist "Members of $g" "$(group_desc "$g")
Space = tick, Enter = save." "${items[@]}") || return
    while read -r name; do [[ -n $name ]] && list+=("$name"); done <<<"$sel"

    # keep members that were not shown (system users)
    IFS=, read -ra cur <<<"$members"
    for m in "${cur[@]}"; do
        [[ -n $m && $shown != *" $m "* ]] && list+=("$m")
    done
    if [[ $g =~ ^(sudo|wheel|admin)$ && ",$members," == *",$ADMIN,"* ]] && ! printf '%s\n' "${list[@]}" | grep -qx "$ADMIN"; then
        ui_yesno "Warning" "You are removing YOURSELF ($ADMIN) from '$g'. You may lose sudo. Continue?" || return
    fi
    run gpasswd -M "$(IFS=,; echo "${list[*]}")" "$g" \
        && ui_msg "Members" "Members of '$g': $(getent group "$g" | cut -d: -f4)
(Changes apply at the next login.)"
}

group_pick_member() { # group
    local g="$1" items=() m arr=()
    IFS=, read -ra arr <<<"$(getent group "$g" | cut -d: -f4)"
    for m in "${arr[@]}"; do [[ -n $m ]] && items+=("$m" "$(user_flags "$m")"); done
    (( ${#items[@]} )) || { ui_msg "Group" "'$g' has no extra members."; return 1; }
    ui_menu "Remove from $g" "Choose a member:" "${items[@]}"
}

group_view() { # group
    local g="$1" gid
    gid=$(getent group "$g" | cut -d: -f3)
    {
        echo "Group       : $g"
        echo "GID         : $gid"
        echo "What it is  : $(group_desc "$g" "$gid")"
        echo
        echo "Primary group of (owns their new files):"
        getent passwd | awk -F: -v gid="$gid" '$4 == gid {print "  " $1}'
        echo
        echo "Extra members (get this group's rights):"
        getent group "$g" | cut -d: -f4 | tr ',' '\n' | sed '/^$/d; s/^/  /'
    } | ui_text "Group: $g"
}
