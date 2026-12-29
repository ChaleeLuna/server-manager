# shellcheck shell=bash
# =============================================================================
#  users/perms.sh - sudo rules, chown, chmod, ACL
# =============================================================================

# sudo_write <user> "<rule>"   -> /etc/sudoers.d/server-manager-<user>, checked by visudo
sudo_write() {
    local u="$1" rule="$2" f="$(sudoers_file "$1")" tmp
    tmp=$(mktemp)
    printf '# Managed by server-manager (%s by %s)\n%s %s\n' "$(date '+%F %T')" "$ADMIN" "$u" "$rule" >"$tmp"
    if visudo -cf "$tmp" >/dev/null 2>"$TMP_FILE"; then
        install -m 0440 -o root -g root "$tmp" "$f"
        log "OK   sudo grant $u: $rule"
        rm -f "$tmp"; return 0
    fi
    log "FAIL sudo grant $u: $rule"
    ui_msg "sudo" "Invalid sudo rule - nothing changed:
$(cat "$TMP_FILE")"
    rm -f "$tmp"; return 1
}

perm_menu() {
    local c u
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "Permissions" "sudo  = let a user run commands as root
chown = change who owns a file     chmod = change read/write/run rights
ACL   = give one extra user/group access to a folder" \
            sudo     "Grant sudo - admin rights: full, no password or some commands" \
            unsudo   "Revoke sudo - take admin rights away from a user" \
            sudolist "Who has sudo - users with admin rights (only shows)" \
            chown    "Change owner - who owns a file / folder (chown)" \
            chmod    "Change mode - read / write / run rights (chmod)" \
            acl      "Give access - one more user/group can use a folder (ACL)" \
            unacl    "Remove access - take an ACL entry off a folder" \
            show     "Show permissions - owner, mode and ACL of a path (only shows)" \
            help     "Help - how permissions work") || return
        case $c in
            sudo)     u=$(pick_user "Grant sudo" f_not_sudo "Every user already has sudo.") && perm_sudo_grant "$u" ;;
            unsudo)   u=$(pick_user "Revoke sudo" f_sudo "Nobody has sudo (except root).") && perm_sudo_revoke "$u" ;;
            sudolist) perm_sudo_list ;;
            chown)    perm_chown ;;
            chmod)    perm_chmod ;;
            acl)      perm_acl add ;;
            unacl)    perm_acl remove ;;
            show)     perm_show ;;
            help)     help_perms ;;
        esac
    done
}

perm_sudo_grant() { # user
    local u="$1" m cmds
    m=$(UI_NOTAGS=1 ui_menu "sudo: $u" "What kind of admin rights for '$u'?" \
        full   "Full sudo - the user types their own password" \
        nopass "Full sudo, no password - for scripts / automation (risky)" \
        cmds   "Some commands only - e.g. restart nginx" \
        group  "Sudo group - add to '${SUDO_GROUP:-sudo}' (same as full sudo)") || return
    case $m in
        full)   sudo_write "$u" "ALL=(ALL:ALL) ALL" ;;
        nopass) sudo_write "$u" "ALL=(ALL:ALL) NOPASSWD: ALL" ;;
        cmds)   cmds=$(ui_input "sudo: $u" "Commands with FULL paths, separated by commas.
Example: /usr/bin/systemctl restart nginx, /usr/bin/apt update
Tip: find a path with:  command -v systemctl") || return
                [[ -n $cmds ]] || return
                sudo_write "$u" "ALL=(root) $cmds" ;;
        group)  [[ -n $SUDO_GROUP ]] || { ui_msg "sudo" "No sudo/wheel group on this system."; return; }
                run gpasswd -a "$u" "$SUDO_GROUP" ;;
    esac && ui_msg "sudo" "sudo granted to '$u'. Applies at the next login."
}

perm_sudo_revoke() { # user
    local u="$1" g other
    if [[ $u == "$ADMIN" ]]; then
        ui_yesno "Warning" "You are revoking sudo from YOURSELF ($ADMIN). You may lose admin access. Continue?" || return
    fi
    ui_yesno "Revoke sudo" "Remove all sudo rights of '$u'?" || return
    [[ -f "$(sudoers_file "$u")" ]] && rm -f "$(sudoers_file "$u")" && log "OK   rm $(sudoers_file "$u")"
    for g in sudo wheel admin; do
        id -nG "$u" | tr ' ' '\n' | grep -qx "$g" && run gpasswd -d "$u" "$g"
    done
    other=$(grep -rlE "^[[:space:]]*$u[[:space:]]" /etc/sudoers /etc/sudoers.d 2>/dev/null)
    ui_msg "Revoke sudo" "sudo rights of '$u' removed.$([[ -n $other ]] && printf '\n\nNOTE: other rules still mention %s in:\n%s\nEdit them with: visudo' "$u" "$other")"
}

perm_sudo_list() {
    {
        {
            printf 'USER\tHOW\tRULE\n'
            local g m f u
            for g in sudo wheel admin; do
                for m in $(getent group "$g" | cut -d: -f4 | tr ',' ' '); do
                    printf '%s\tgroup %s\tALL (full sudo)\n' "$m" "$g"
                done
            done
            for f in "${SUDOERS_PREFIX}"*; do
                [[ -f $f ]] || continue
                grep -v '^#' "$f" | while read -r u rest; do printf '%s\t%s\t%s\n' "$u" "$(basename "$f")" "$rest"; done
            done
            grep -hvE '^[[:space:]]*(#|$|Defaults|@includedir)' /etc/sudoers /etc/sudoers.d/* 2>/dev/null \
                | grep -v "Managed by" | grep -vE '^[[:space:]]*%' | while read -r u rest; do
                    [[ -f "$(sudoers_file "$u")" ]] || printf '%s\tsudoers\t%s\n' "$u" "$rest"
                done
        } | table 3 20
        echo
        echo "Group rules (%group) in sudoers:"
        grep -hE '^[[:space:]]*%' /etc/sudoers /etc/sudoers.d/* 2>/dev/null | sed 's/^/  /'
    } | ui_text "Who has sudo"
}

ask_path() { # title
    local p
    p=$(ui_input "$1" "Full path of the file or folder. Example: /var/www/site") || return 1
    [[ -e $p ]] || { ui_msg "$1" "Path not found: $p"; return 1; }
    case "$(realpath "$p")" in
        /|/etc|/bin|/sbin|/usr|/usr/*bin|/lib|/lib64|/boot|/proc|/sys|/dev|/var|/root|/home|/run)
            ui_msg "$1" "Refusing to change a system folder: $p"; return 1 ;;
    esac
    printf '%s' "$p"
}

perm_chown() {
    local p u g r=() n gid items=()
    p=$(ask_path "chown - change owner") || return
    u=$(pick_user "New owner of $p") || return
    items=("$(id -gn "$u")" "primary group of $u (recommended)")
    while IFS=: read -r n _ gid _; do
        [[ $n != "${items[0]}" ]] && group_visible "$n" "$gid" && items+=("$n" "$(group_desc "$n" "$gid")")
    done < <(getent group | sort)
    g=$(choose "chown" "Owner group, e.g. www-data so the web server can read it." "" "Owner group (empty = primary group of $u):" "${items[@]}") || return
    [[ -z $g ]] && g=$(id -gn "$u")
    group_exists "$g" || { ui_msg "chown" "Group '$g' not found."; return; }
    [[ -d $p ]] && ui_yesno "chown" "Apply to everything inside $p as well (recursive)?" && r=(-R)
    run chown "${r[@]}" "$u:$g" "$p" && ui_msg "chown" "$(ls -ld "$p")"
}

perm_chmod() {
    local p m r=() items=()
    p=$(ask_path "chmod - change mode") || return
    if [[ -d $p ]]; then
        items=(755 "owner all, others open and read" 750 "owner all, group opens and reads, others none"
               770 "owner and group all, others none" 700 "owner only" 775 "owner and group all, others open and read")
    else
        items=(644 "owner writes, others read" 640 "owner writes, group reads, others none"
               600 "owner only (private files, keys)" 664 "owner and group write, others read" 755 "a program everybody may run")
    fi
    m=$(choose "chmod" "Current: $(stat -c '%A (%a)' "$p")" "" "Current: $(stat -c '%A (%a)' "$p")

Digits = owner / group / others.  r=4  w=2  x=1 (add them up)
  755 owner all, others read+run     750 owner all, group read+run, others none
  644 owner read+write, others read  600 owner only (private files, keys)
Symbolic also works: g+w   o-rwx   u+x" "${items[@]}" \
        g+w "let the group write" o-rwx "take everything from others" u+x "make it runnable for the owner") || return
    [[ $m =~ ^[0-7]{3,4}$ || $m =~ ^[ugoa]*[-+=][rwxXst]*(,[ugoa]*[-+=][rwxXst]*)*$ ]] \
        || { ui_msg "chmod" "Invalid mode '$m'."; return; }
    [[ -d $p ]] && ui_yesno "chmod" "Apply to everything inside $p as well (recursive)?
Careful: numeric modes like 644 on folders make them unusable - use symbolic (g+w) for recursive changes." && r=(-R)
    run chmod "${r[@]}" "$m" "$p" && ui_msg "chmod" "$(ls -ld "$p")"
}

perm_acl() { # add|remove
    command -v setfacl >/dev/null || { ui_msg "ACL" "setfacl is not installed.
Install it:  apt install acl   or   dnf install acl"; return; }
    local p who kind rights r=()
    p=$(ask_path "ACL") || return
    if [[ $1 == remove ]]; then perm_acl_remove "$p"; return; fi
    kind=$(UI_NOTAGS=1 ui_menu "ACL" "Who gets the access?" \
        u "One user - give access to a single user" \
        g "A group - give access to every member of a group") || return
    if [[ $kind == u ]]; then who=$(pick_user "ACL user") || return
    else who=$(pick_group "ACL group") || return; fi
    [[ -d $p ]] && ui_yesno "ACL" "Apply to everything inside $p, and to new files created later (recursive + default)?" && r=(-R)

    rights=$(UI_NOTAGS=1 ui_menu "ACL" "Rights for '$who' on $p:" \
        rX   "Read only - open folders, read files" \
        rwX  "Read and write - also create, change and delete files" \
        none "No access - deny this user / group on purpose") || return
    [[ $rights == none ]] && rights="---"
    run setfacl "${r[@]}" -m "$kind:$who:$rights" "$p" || return
    (( ${#r[@]} )) && run setfacl -R -d -m "$kind:$who:$rights" "$p"
    perm_show "$p"
}

perm_acl_remove() { # path  - lists the extra users/groups that have an ACL entry
    local p="$1" items=() e kind who rights sel r=()
    while IFS=: read -r kind who rights; do
        [[ -n $who ]] && items+=("$kind:$who" "$rights")
    done < <(getfacl -pc "$p" 2>/dev/null | grep -E '^(user|group):[^:]+:' | sed 's/^user/u/; s/^group/g/' | sort -u)
    if (( ${#items[@]} == 0 )); then
        ui_msg "ACL" "$p has no extra ACL entries - only the normal owner / group / others rights."; return
    fi
    e=$(ui_menu "Remove ACL" "Extra access on $p (u = user, g = group):" "${items[@]}") || return
    [[ -d $p ]] && ui_yesno "ACL" "Remove it from everything inside $p as well (recursive)?" && r=(-R)
    run setfacl "${r[@]}" -x "$e" "$p" && { (( ${#r[@]} )) && setfacl -R -d -x "$e" "$p" 2>/dev/null; :; }
    perm_show "$p"
}

perm_show() { # [path]
    local p="${1:-}"
    [[ -z $p ]] && { p=$(ui_input "Show permissions" "Path:") || return; }
    [[ -e $p ]] || { ui_msg "Show" "Path not found: $p"; return; }
    {
        echo "Path   : $p"
        echo "Owner  : $(stat -c '%U' "$p")    Group: $(stat -c '%G' "$p")"
        echo "Mode   : $(stat -c '%A  (%a)' "$p")"
        echo "Type   : $(stat -c '%F' "$p")"
        echo
        echo "How to read the mode  (- rwx rwx rwx = type, owner, group, others):"
        echo "  r = read   w = write   x = run file / open folder   - = not allowed"
        if command -v getfacl >/dev/null; then
            echo
            echo "ACL (extra users/groups with access):"
            getfacl -p "$p" 2>/dev/null | grep -v '^#' | sed '/^$/d; s/^/  /'
        fi
    } | ui_text "Permissions: $p"
}
