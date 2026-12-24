# shellcheck shell=bash
# =============================================================================
#  users/access.sh - lock, ban, SSH block, kill sessions, access report
#  Every action lists only the users it applies to (e.g. Unban lists banned
#  users) and says so plainly when there is nobody.
# =============================================================================

access_menu() {
    local c u nb nl ns
    while :; do
        nb=$(access_count f_banned); nl=$(access_count f_locked); ns=$(ssh_denied_list | wc -l)
        c=$(UI_NOTAGS=1 ui_menu "Access control" "Banned: $nb   Locked: $nl   SSH-blocked: $ns
Lock = no password login | Ban = no login at all | Block SSH = no remote login" \
            ban      "Ban - no login at all: lock, expire, kick (undo: Unban)" \
            unban    "Unban - give a banned account its login back ($nb banned)" \
            lock     "Lock password - no password login, SSH keys still work" \
            unlock   "Unlock password - allow password login again ($nl locked)" \
            sshdeny  "Block SSH - this user can no longer log in remotely" \
            sshallow "Unblock SSH - allow remote login again ($ns blocked)" \
            kick     "Kill sessions - end every login and program of a user" \
            report   "Report - banned, locked, expired, SSH-blocked (only shows)" \
            help     "Help - which one should I use?") || return
        case $c in
            ban)      u=$(pick_user "Ban user" f_bannable "No user can be banned: everyone is already banned or protected (root / you).") \
                          && user_ban "$u" ;;
            unban)    u=$(pick_user "Unban user" f_banned "Nobody is banned yet.") && user_unban "$u" ;;
            lock)     u=$(pick_user "Lock user" f_lockable "No user can be locked: everyone is already locked, banned or protected.") \
                          && run usermod -L "$u" && ui_msg "Lock" "Password login of '$u' is locked.
SSH keys still work - use Ban or Block SSH to stop those too." ;;
            unlock)   u=$(pick_user "Unlock user" f_locked "No user is locked.
(Banned users are unlocked with Unban.)") && user_unlock "$u" ;;
            sshdeny)  u=$(pick_user "Block SSH" f_ssh_allowed "No user can be blocked: everyone is already blocked or protected.") \
                          && ssh_deny_set "$u" add ;;
            sshallow) u=$(pick_user "Unblock SSH" f_ssh_denied "Nobody is blocked from SSH.") && ssh_deny_set "$u" remove ;;
            kick)     u=$(pick_user "Kill sessions" f_has_procs "No user (other than you) has running sessions or programs right now.") \
                          && user_kick "$u" ;;
            report)   access_report ;;
            help)     help_access ;;
        esac
    done
}

access_count() { # filter_fn -> number of matching users
    local n=0 u
    while IFS='|' read -r u _; do "$1" "$u" && (( n++ )); done < <(collect_users)
    echo "$n"
}

user_unlock() { # user
    local u="$1" out pw
    out=$(usermod -U "$u" 2>&1) && log "OK   usermod -U $u"
    if pw_usable "$u"; then
        ui_msg "Unlock" "Password login of '$u' is unlocked."; return
    fi
    ui_yesno "Unlock" "'$u' has no password yet, so there is nothing to unlock.
${out:+$out
}
Generate a new password now?" || return
    user_reset_password "$u"
}

user_kick() { # user
    local n; n=$(pgrep -u "$1" | wc -l)
    ui_yesno "Kill sessions" "Stop ALL $n programs of '$1'? This logs them out immediately.
They can log in again - use Ban to stop that." || return
    pkill -KILL -u "$1"
    log "OK   pkill -KILL -u $1"
    ui_msg "Kill sessions" "All programs of '$1' were stopped."
}

# do_ban <user> <reason>  - no questions asked (used by Ban and Security audit)
do_ban() {
    local u="$1" reason="$2"
    is_banned "$u" && return 0
    getent passwd "$u" | cut -d: -f7 >"$BAN_DIR/$u"
    echo "$(date '+%F %T') by $ADMIN: $reason" >>"$BAN_DIR/$u"
    usermod -L "$u" 2>/dev/null
    chage -E 0 "$u"
    usermod -s "$(command -v nologin || echo /usr/sbin/nologin)" "$u"
    pkill -KILL -u "$u" 2>/dev/null
    log "BAN  $u reason: $reason"
}

user_ban() { # user
    local u="$1" reason
    reason=$(ui_input "Ban $u" "Reason (saved in the audit log). Example: left the company") || return
    ui_yesno "Ban $u" "Ban '$u'? This will:
 - lock the password
 - expire the account (SSH keys stop working too)
 - set the shell to nologin
 - stop all running programs of '$u'
Files are kept. Unban restores everything." || return
    do_ban "$u" "${reason:-no reason given}"
    ui_msg "Ban" "'$u' is banned. Undo: Access control > Unban."
}

user_unban() { # user
    local u="$1" shell
    shell=$(head -n1 "$BAN_DIR/$u")
    usermod -U "$u" 2>/dev/null
    chage -E -1 "$u"
    [[ -n $shell ]] && usermod -s "$shell" "$u"
    rm -f "$BAN_DIR/$u"
    log "UNBAN $u"
    if pw_usable "$u"; then
        ui_msg "Unban" "'$u' is restored (shell: $shell)."
    elif ui_yesno "Unban" "'$u' is restored (shell: $shell), but has no usable password.
Generate a new password now?"; then
        user_reset_password "$u"
    fi
}

# ssh_deny_set <user> add|remove [quiet]
ssh_deny_set() {
    local u="$1" action="$2" quiet="${3:-}" list
    list=$(ssh_denied_list | grep -vx "$u")
    [[ $action == add ]] && list=$(printf '%s\n%s' "$list" "$u")
    list=$(echo "$list" | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')

    ssh_apply "$SSH_DENY_FILE" "${list:+DenyUsers $list}" || return 1
    if [[ $action == add ]]; then pkill -KILL -u "$u" -x sshd 2>/dev/null; fi
    [[ -n $quiet ]] || ui_msg "SSH" "SSH login for '$u' is now $([[ $action == add ]] && echo "BLOCKED (open SSH sessions were closed)" || echo allowed)."
}


access_report() {
    {
        local f u any=0
        echo "BANNED (by this tool)"
        for f in "$BAN_DIR"/*; do [[ -f $f ]] && any=1; done
        if (( any )); then
            {
                printf 'USER\tBANNED ON / BY / REASON\n'
                for f in "$BAN_DIR"/*; do [[ -f $f ]] && printf '%s\t%s\n' "$(basename "$f")" "$(sed -n 2p "$f")"; done
            } | table 2 | sed 's/^/  /'
        else
            echo "  Nobody is banned."
        fi
        echo
        echo "PASSWORD LOCKED (SSH keys may still work)"
        while IFS='|' read -r u _; do f_locked "$u" && echo "  $u"; done < <(collect_users) | or_none "Nobody is locked."
        echo
        echo "EXPIRED"
        while IFS='|' read -r u _; do is_expired "$u" && ! is_banned "$u" && echo "  $u"; done < <(collect_users) | or_none "No expired accounts."
        echo
        echo "SSH BLOCKED (DenyUsers)"
        ssh_denied_list | sed 's/^/  /' | or_none "Nobody is blocked from SSH."
    } | ui_text "Access report"
}
