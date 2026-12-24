# shellcheck shell=bash
# =============================================================================
#  User Management - users, groups, SSH keys, access control, permissions, root
# =============================================================================

source_module_files "$(dirname "${BASH_SOURCE[0]}")"

users_menu() {
    local c
    while :; do
        c=$(ui_menu "User Management" "Users: $(collect_users | wc -l)   sudo group: ${SUDO_GROUP:-none}   root: $(root_summary)" \
            list    "List users (table)" \
            info    "User details - groups, status, last logins" \
            add     "Add a new user (password generated)" \
            edit    "Edit user - password, shell, groups, rename ..." \
            keys    "SSH keys of a user - add / list / remove" \
            delete  "Delete a user" \
            access  "Access control - lock / ban / block SSH / kick" \
            groups  "Groups - create, delete, members, what each means" \
            perms   "Permissions - sudo, chown, chmod, folder ACL" \
            root    "Root account - disable / enable root login" \
            system  "Show system accounts in lists: $( (( SHOW_SYSTEM )) && echo "ON - hide" || echo "OFF - show")" \
            help    "Help - what all of this means") || return
        case $c in
            list)   user_list ;;
            info)   user_info ;;
            add)    user_add ;;
            edit)   user_edit_menu ;;
            keys)   ssh_keys_pick_user ;;
            delete) user_delete ;;
            access) access_menu ;;
            groups) group_menu ;;
            perms)  perm_menu ;;
            system) SHOW_SYSTEM=$(( 1 - SHOW_SYSTEM )) ;;
            root)   root_menu ;;
            help)   help_menu ;;
        esac
    done
}

register_module "User Management" "users, groups, SSH keys, permissions" users_menu
