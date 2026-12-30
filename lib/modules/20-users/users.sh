# shellcheck shell=bash
# =============================================================================
#  users/users.sh - list, details, add, delete, edit users
# =============================================================================

# 16 random characters, without look-alikes (0 O 1 l I) so it is easy to read out
gen_password() {
    local p=""
    while (( ${#p} < 16 )); do
        p+=$(LC_ALL=C tr -dc 'A-HJ-NP-Za-km-z2-9@#%+=' </dev/urandom | head -c 16)
        p=${p:0:16}
    done
    printf '%s' "$p"
}

# Generate a new password, force a change at next login, show it once.
user_reset_password() { # user
    local u="$1" pw
    pw=$(gen_password)
    set_password "$u" "$pw" || return 1
    usermod -U "$u" 2>/dev/null
    chage -d 0 "$u" && log "OK   chage -d 0 $u"
    ui_msg "New password for $u" "Password : $pw

Shown ONCE - copy it now and send it to '$u' privately.
'$u' must choose a new password at the next login."
}

ask_new_password() { # username  -> prints password
    local p1 p2 choice
    choice=$(UI_NOTAGS=1 ui_menu "Password for $1" "How do you want to set the password?" \
        type "Type it - I choose the password myself" \
        gen  "Generate - a random 16-character password") || return 1
    if [[ $choice == gen ]]; then
        p1=$(LC_ALL=C tr -dc 'A-Za-z0-9@#%+=_' </dev/urandom | head -c 16)
        ui_msg "Generated password" "Password for '$1':

    $p1

Copy it now - it will not be shown again."
        printf '%s' "$p1"; return 0
    fi
    while :; do
        p1=$(ui_password "Password for $1" "Enter new password:") || return 1
        p2=$(ui_password "Password for $1" "Confirm password:")    || return 1
        if [[ -z $p1 ]]; then ui_msg "Password" "Password cannot be empty."; continue; fi
        if [[ $p1 != "$p2" ]]; then ui_msg "Password" "Passwords do not match."; continue; fi
        if (( ${#p1} < 8 )) && ! ui_yesno "Weak password" "Password is shorter than 8 characters. Use it anyway?"; then
            continue
        fi
        printf '%s' "$p1"; return 0
    done
}

set_password() { # user password   (sent through stdin, never on the command line)
    if printf '%s:%s\n' "$1" "$2" | chpasswd 2>"$TMP_FILE"; then
        log "OK   password changed for $1"
        return 0
    fi
    log "FAIL password change for $1"
    ui_msg "Error" "chpasswd failed:
$(cat "$TMP_FILE")"
    return 1
}

user_list() {
    {
        {
            printf 'USER\tUID\tSTATUS\tSHELL\tGROUPS\tFULL NAME\n'
            local name uid gecos
            while IFS='|' read -r name uid gecos; do
                printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$uid" "$(user_flags "$name")" \
                    "$(getent passwd "$name" | cut -d: -f7 | sed 's|.*/||')" \
                    "$(id -nG "$name" 2>/dev/null | tr ' ' ',')" "${gecos%%,*}"
            done < <(collect_users)
        } | table "3,5,6" 16
        echo
        status_legend
    } | ui_text "Users"
}

user_info() {
    local u; u=${1:-$(pick_user "User details")} || return
    [[ -n $u ]] || return
    local primary; primary=$(id -gn "$u")
    {
        echo "ACCOUNT"
        getent passwd "$u" | awk -F: '{
            printf "  User name   : %s\n  UID / GID   : %s / %s\n  Full name   : %s\n  Home folder : %s\n  Login shell : %s\n", $1, $3, $4, $5, $6, $7 }'
        echo "  Status      : $(user_flags "$u")"
        echo "  Admin(sudo) : $(is_sudo "$u" && echo yes || echo no)"
        is_deploy_user "$u" && echo "  Can deploy  : $(du_apps "$u" | paste -sd, | sed 's/,/, /g')"
        echo "  SSH login   : $(is_ssh_denied "$u" && echo BLOCKED || echo allowed)"
        echo "  SSH keys    : $(count_ssh_keys "$u")"
        echo "  Processes   : $(pgrep -u "$u" 2>/dev/null | wc -l) running"
        echo
        echo "GROUPS"
        {
            printf 'GROUP\tTYPE\tWHAT IT MEANS\n'
            local g
            for g in $(id -nG "$u"); do
                printf '%s\t%s\t%s\n' "$g" "$([[ $g == "$primary" ]] && echo primary || echo extra)" "$(group_desc "$g")"
            done
        } | table 3 16 | sed 's/^/  /'
        echo
        echo "PASSWORD & EXPIRY"
        chage -l "$u" 2>&1 | sed -E 's/[[:space:]]*:[[:space:]]*/|/' | awk -F'|' '{printf "  %-38s %s\n", $1 ":", $2}'
        echo
        echo "LAST LOGINS"
        if command -v last >/dev/null; then
            last -n 8 -w "$u" 2>/dev/null | grep -v '^$' | grep -v '^wtmp' | sed 's/^/  /'
        fi
        if [[ -f "$(sudoers_file "$u")" ]]; then
            echo; echo "SUDO RULE ($(sudoers_file "$u"))"
            grep -v '^#' "$(sudoers_file "$u")" | sed 's/^/  /'
        fi
        if is_banned "$u"; then
            echo; echo "BAN"; sed -n '2,$p' "$BAN_DIR/$u" | sed 's/^/  /'
        fi
    } | ui_text "Details: $u"
}

DANGER_GROUPS_RE='^(sudo|wheel|admin|docker|lxd|incus|disk|shadow)$'

user_add() {
    local c
    c=$(UI_NOTAGS=1 ui_menu "Add user" "What is the account for?" \
        person "A person - terminal, password, the rights you choose" \
        deploy "Deploy only - just the apps you tick (best for deploys, CI)") || return
    if [[ $c == deploy ]]; then user_add_deploy; else user_add_person; fi
}

user_add_person() {
    local u name groups=() items=() g gid sel sudo_mode="" danger=()
    while :; do
        u=$(ui_input "Add user (1/4)" "Login name for the new user.
Lowercase letters, digits, _ - . (max 32). Example: somchai") || return
        if ! valid_name "$u"; then ui_msg "Add user" "Invalid username: '$u'"; continue; fi
        if user_exists "$u";  then ui_msg "Add user" "User '$u' already exists."; continue; fi
        break
    done
    name=$(ui_input "Add user (2/4)" "Full name or note - who uses this account (optional).
Example: Somchai Jaidee - developer") || return

    while IFS=: read -r g _ gid _; do
        group_visible "$g" "$gid" || continue
        [[ $g =~ ^(sudo|wheel|admin)$ ]] && continue      # sudo is asked separately
        items+=("$g" "$(group_desc "$g" "$gid")" OFF)
    done < <(getent group | sort)
    if (( ${#items[@]} )); then
        sel=$(ui_checklist "Add user (3/4): extra groups" "Extra groups give '$u' extra rights. Space = tick, Enter = OK.
Nothing ticked = normal user (recommended if unsure)." "${items[@]}") || return
        while read -r g; do [[ -n $g ]] && groups+=("$g"); done <<<"$sel"
    fi
    for g in "${groups[@]}"; do [[ $g =~ $DANGER_GROUPS_RE ]] && danger+=("$g"); done
    if (( ${#danger[@]} )) && ! ui_yesno "Warning" "Group(s) ${danger[*]} give '$u' the same power as root
(e.g. a docker member can mount the whole disk into a container).

Keep them?"; then
        local keep=()
        for g in "${groups[@]}"; do [[ $g =~ $DANGER_GROUPS_RE ]] || keep+=("$g"); done
        groups=("${keep[@]}")
    fi

    sudo_mode=$(UI_NOTAGS=1 ui_menu "Add user (4/4): admin rights" "Give '$u' administrator (sudo) rights?
sudo lets a user run commands as root. Only give it to people who manage the server." \
        no     "No - normal user (recommended)" \
        full   "Yes, full sudo - asks the user's own password" \
        nopass "Yes, sudo without password - only for automation") || return

    # --- create -------------------------------------------------------------
    local args=(-m -s /bin/bash)
    [[ -n $name ]] && args+=(-c "$name")
    (( ${#groups[@]} )) && args+=(-G "$(IFS=,; echo "${groups[*]}")")
    run useradd "${args[@]}" "$u" || return

    local home pw
    home=$(getent passwd "$u" | cut -d: -f6)
    chmod 750 "$home" 2>/dev/null                         # private home folder
    pw=$(gen_password)
    set_password "$u" "$pw"
    chage -d 0 "$u" && log "OK   chage -d 0 $u"            # must choose own password
    case $sudo_mode in
        full)   sudo_write "$u" "ALL=(ALL:ALL) ALL" ;;
        nopass) sudo_write "$u" "ALL=(ALL:ALL) NOPASSWD: ALL" ;;
    esac

    local sudo_text="no"
    [[ $sudo_mode == full ]]   && sudo_text="yes (asks own password)"
    [[ $sudo_mode == nopass ]] && sudo_text="yes (NO password)"

    ui_msg "User created" "User '$u' was created.

  User        : $u${name:+  ($name)}
  Password    : $pw
                ^ shown ONCE - copy it now
  Home        : $home  (private: 750)
  Shell       : /bin/bash
  Groups      : $(id -nG "$u" | sed 's/ /, /g')
  sudo        : $sudo_text
  First login : must choose a new password

Next steps
  1. Send the password to the owner privately (not in a group chat).
  2. Ask for their SSH public key (next screen) - safer than passwords."

    if ui_yesno "SSH key for $u" "Add an SSH public key for '$u' now? (recommended)

The owner runs this on THEIR computer and sends you the output:
  cat ~/.ssh/id_ed25519.pub
(no key yet? create one with:  ssh-keygen -t ed25519)"; then
        user_add_key "$u"
    fi
}

user_delete() {
    local u rm_home=0 opt
    u=$(pick_user "Delete user" f_modifiable "No user can be deleted: root and your own account ($ADMIN) are protected.") || return
    opt=$(UI_NOTAGS=1 ui_menu "Delete '$u'" "What should happen to the home folder ($(getent passwd "$u" | cut -d: -f6))?" \
        keep   "Keep home - delete the account, keep the home folder" \
        backup "Back up home - save to /root/server-manager-backup, delete all" \
        remove "Delete all - account AND home folder (cannot be undone)") || return
    ui_yesno "Confirm delete" "Really delete user '$u'?
All running programs of '$u' will be stopped.

This cannot be undone." || return

    if [[ $opt == backup ]]; then
        local home; home=$(getent passwd "$u" | cut -d: -f6)
        mkdir -p /root/server-manager-backup && chmod 700 /root/server-manager-backup
        run tar -czf "/root/server-manager-backup/${u}-$(date +%Y%m%d-%H%M%S).tar.gz" \
            -C "$(dirname "$home")" "$(basename "$home")" || return
        rm_home=1
    fi
    [[ $opt == remove ]] && rm_home=1

    pkill -KILL -u "$u" 2>/dev/null; sleep 1
    if (( rm_home )); then run userdel -r "$u" || return
    else run userdel "$u" || return; fi

    rm -f "$(sudoers_file "$u")" "$BAN_DIR/$u"
    is_ssh_denied "$u" && ssh_deny_set "$u" remove quiet
    ui_msg "Delete user" "User '$u' deleted.$([[ $opt == backup ]] && echo "
Backup saved in /root/server-manager-backup/")"
}

user_edit_menu() {
    local u c v cur extra
    u=$(pick_user "Edit user") || return
    while :; do
        user_exists "$u" || return
        if is_deploy_user "$u"; then extra=(apps "Deploy apps - which apps this account may deploy")
        else extra=(only "Make deploy only - can deploy chosen apps, nothing else"); fi
        c=$(UI_NOTAGS=1 ui_menu "Edit: $u" "Name: $(getent passwd "$u" | cut -d: -f5)   Status: $(user_flags "$u")
Groups: $(id -nG "$u")" "${extra[@]}" \
            reset   "Reset password - a new one is made and shown once" \
            passwd  "Set password - type it myself" \
            name    "Full name - change the name / note" \
            shell   "Login shell - bash, nologin ..." \
            groups  "Extra groups - sudo, docker, www-data ..." \
            primary "Primary group - the group that owns new files" \
            rename  "Rename login - new login name, moves the home folder too" \
            home    "Home folder - change where it is" \
            expire  "Expiry date - the account turns off on a date" \
            age     "Password max age - force a change every N days" \
            force   "Force change - new password at the next login") || return
        case $c in
            apps)   user_deploy_apps "$u" ;;
            only)   user_make_deploy "$u" ;;
            reset)  ui_yesno "Reset password" "Generate a new password for '$u'? The old one stops working." && user_reset_password "$u" ;;
            passwd) v=$(ask_new_password "$u") && set_password "$u" "$v" && ui_msg "Password" "Password changed for '$u'." ;;
            name)   cur=$(getent passwd "$u" | cut -d: -f5)
                    v=$(ui_input "Full name" "Full name / note for '$u':" "$cur") && run usermod -c "$v" "$u" ;;
            shell)  v=$(pick_shell "$(getent passwd "$u" | cut -d: -f7)") && run usermod -s "$v" "$u" ;;
            groups) user_set_groups "$u" ;;
            primary) v=$(pick_group "Primary group for $u") && run usermod -g "$v" "$u" ;;
            rename) user_rename "$u" && u=$RENAMED_TO ;;
            home)   cur=$(getent passwd "$u" | cut -d: -f6)
                    v=$(ui_input "Home folder" "New home folder for '$u':" "$cur") || continue
                    if ui_yesno "Home folder" "Move existing files from $cur to $v?"; then run usermod -d "$v" -m "$u"
                    else run usermod -d "$v" "$u"; fi ;;
            expire) user_expire "$u" ;;
            age)    v=$(choose "Password max age" "The password of '$u' must be changed every ..." "" "Number of days, e.g. 90:" \
                        never "never expires" 30 days 60 days 90 days 180 days 365 days) || continue
                    [[ $v == never ]] && v=-1
                    [[ $v =~ ^-?[0-9]+$ ]] && run chage -M "$v" "$u" ;;
            force)  run chage -d 0 "$u" && ui_msg "Password" "'$u' must change the password at next login." ;;
        esac
    done
}

RENAMED_TO=""
user_rename() { # user  -> sets RENAMED_TO
    local u="$1" v
    guard "$u" || return 1
    v=$(ui_input "Rename" "New login name for '$u':") || return 1
    valid_name "$v" || { ui_msg "Rename" "Invalid name '$v'."; return 1; }
    user_exists "$v" && { ui_msg "Rename" "'$v' already exists."; return 1; }
    if pgrep -u "$u" >/dev/null; then
        ui_msg "Rename" "'$u' has running programs. Use Access control > Kill sessions first."; return 1
    fi
    run usermod -l "$v" -d "/home/$v" -m "$u" || return 1
    group_exists "$u" && ! group_exists "$v" && run groupmod -n "$v" "$u"
    if [[ -f "$(sudoers_file "$u")" ]]; then
        local rule; rule=$(grep -v '^#' "$(sudoers_file "$u")" | sed "s/^$u //")
        rm -f "$(sudoers_file "$u")"; sudo_write "$v" "$rule"
    fi
    [[ -f "$BAN_DIR/$u" ]] && mv "$BAN_DIR/$u" "$BAN_DIR/$v"
    if is_ssh_denied "$u"; then ssh_deny_set "$u" remove quiet; ssh_deny_set "$v" add quiet; fi
    RENAMED_TO=$v
    ui_msg "Rename" "'$u' renamed to '$v' (home: /home/$v)."
}

user_set_groups() { # user
    local u="$1" items=() g gid members sel list=() primary shown=" "
    primary=$(id -gn "$u")
    while IFS=: read -r g _ gid members; do
        [[ $g == "$primary" ]] && continue
        group_visible "$g" "$gid" || continue
        items+=("$g" "$(group_desc "$g" "$gid")" "$( [[ ",$members," == *",$u,"* ]] && echo ON || echo OFF )")
        shown+="$g "
    done < <(getent group | sort)
    sel=$(ui_checklist "Groups of $u" "Tick the extra groups for '$u'. Space = tick, Enter = save.
Primary group '$primary' is always kept." "${items[@]}") || return

    while read -r g; do [[ -n $g ]] && list+=("$g"); done <<<"$sel"
    # keep groups that were hidden from the list (system groups)
    for g in $(id -nG "$u"); do
        [[ $g == "$primary" || $shown == *" $g "* ]] || list+=("$g")
    done
    run usermod -G "$(IFS=,; echo "${list[*]}")" "$u" && ui_msg "Groups" "Groups of '$u': $(id -nG "$u")
(Changes apply at the next login.)"
}

user_expire() { # user
    local u="$1" v d items=(never "the account stays")
    for d in 7 14 30 60 90 180 365; do items+=("$(date -d "+$d days" +%F)" "in $d days"); done
    v=$(choose "Account expiry" "After this date '$u' cannot log in at all (good for temporary staff)." "" \
        "Date as YYYY-MM-DD, or never:" "${items[@]}") || return
    if [[ $v == never || -z $v ]]; then run chage -E -1 "$u" && ui_msg "Expiry" "'$u' never expires."; return; fi
    d=$(date -d "$v" +%F 2>/dev/null) || { ui_msg "Expiry" "Invalid date '$v'."; return; }
    run chage -E "$d" "$u" && ui_msg "Expiry" "'$u' expires on $d."
}
