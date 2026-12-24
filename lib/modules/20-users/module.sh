# shellcheck shell=bash
# =============================================================================
#  User Management - users, groups, SSH keys, access control, permissions, root
# =============================================================================

source_module_files "$(dirname "${BASH_SOURCE[0]}")"

users_menu() {
    local c sys
    while :; do
        if (( SHOW_SYSTEM )); then sys="ON - choose to hide them"; else sys="OFF - choose to show them"; fi
        c=$(UI_NOTAGS=1 ui_menu "User Management" "Users: $(collect_users | wc -l)   sudo group: ${SUDO_GROUP:-none}   root: $(root_summary)" \
            list    "List users - table of every user (only shows)" \
            info    "User details - groups, status, last logins (only shows)" \
            add     "Add user - new account, a password is made for you" \
            edit    "Edit user - password, shell, groups, rename ..." \
            keys    "SSH keys - add, list or remove the login keys of a user" \
            delete  "Delete user - remove an account (asks about its home folder)" \
            access  "Access control - lock, ban, block SSH, kill sessions" \
            groups  "Groups - create, delete, members, what each group means" \
            perms   "Permissions - sudo, file owner, rwx rights, folder ACL" \
            root    "Root account - disable or enable logging in as root" \
            system  "Show system accounts - now $sys" \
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
