# shellcheck shell=bash
# =============================================================================
#  users/root.sh - disable / enable the root account safely
#
#  Two independent switches:
#    1. root password  - locked = nobody can log in as root with a password
#                        (console, su). "sudo -i" from an admin still works.
#    2. root over SSH  - PermitRootLogin no / prohibit-password / yes
#                        written to sshd_config.d/01-server-manager-root.conf
#                        (01- so it wins over other drop-ins: first value wins)
# =============================================================================

ROOT_SSH_FILE="/etc/ssh/sshd_config.d/01-server-manager-root.conf"

root_pw_state() {
    case "$(pw_hash root)" in
        '!'*|'*'*) echo locked ;;
        '')        echo EMPTY ;;
        *)         echo set ;;
    esac
}

root_ssh_state() { ssh_effective permitrootlogin root; }

root_summary() {
    local p s
    p=$(root_pw_state); s=$(root_ssh_state)
    [[ $p == locked && ( $s == no || $s == sshd-not-installed ) ]] && { echo "disabled"; return; }
    echo "password $p, ssh $s"
}

# Admins (other than root) who can still get root after root is disabled
root_admins() {
    local u uid
    while IFS=: read -r u _ uid _; do
        (( uid == 0 )) && continue
        is_sudo "$u" || continue
        is_banned "$u" && continue
        is_expired "$u" && continue
        echo "$u"
    done < <(getent passwd)
}

admin_note() { # user -> how this admin can use sudo
    local rule=""
    [[ -f "$(sudoers_file "$1")" ]] && rule=$(grep -v '^#' "$(sudoers_file "$1")")
    if [[ $rule == *NOPASSWD* ]]; then echo "sudo without password"
    elif is_locked "$1"; then echo "PASSWORD LOCKED - sudo will ask a password it cannot get!"
    else echo "ok (sudo with own password)"; fi
}

root_status_page() {
    local a
    {
        echo "ROOT ACCOUNT"
        echo "  Password login : $(root_pw_state)"
        echo "                   locked = no password login as root, 'su' blocked"
        echo "  SSH login      : PermitRootLogin $(root_ssh_state)"
        echo "                   no = blocked, prohibit-password = key only,"
        echo "                   yes = password allowed"
        echo "  Login shell    : $(getent passwd root | cut -d: -f7)"
        echo "  Managed file   : $([[ -f $ROOT_SSH_FILE ]] && echo "$ROOT_SSH_FILE" || echo none)"
        echo
        echo "OTHER ADMINS (can still become root with sudo)"
        a=$(root_admins)
        if [[ -z $a ]]; then
            echo "  NONE!  Create a user with sudo before disabling root."
        else
            {
                printf 'USER\tSUDO ACCESS\n'
                for u in $a; do printf '%s\t%s\n' "$u" "$(admin_note "$u")"; done
            } | table 2 | sed 's/^/  /'
        fi
        echo
        echo "WHY DISABLE ROOT?"
        echo "  'root' exists on every Linux server, so attackers guess its password."
        echo "  With root disabled, admins log in with their own name and use sudo:"
        echo "  every action is logged under a real person."
    } | ui_text "Root account status"
}

# Make sure someone can still administer the server after root is disabled.
root_safety_check() {
    local admins ok=() u
    admins=$(root_admins)
    for u in $admins; do
        [[ $(admin_note "$u") == ok* || $(admin_note "$u") == *without* ]] && ok+=("$u")
    done
    if (( ${#ok[@]} == 0 )); then
        ui_msg "Not safe" "No other usable admin was found.

If root is disabled now, NOBODY could administer this server.
First create a user and give it sudo:
  User Management > Add user  (answer Yes to admin rights)
or Permissions > Grant sudo."
        return 1
    fi
    if [[ $ADMIN == root ]]; then
        ui_yesno "Warning" "You are logged in directly as ROOT.

Before continuing, open a NEW terminal and check that you can log in as
one of: ${ok[*]}
and run 'sudo -i'. Keep this session open until that works.

Continue?" || return 1
    fi
    return 0
}

root_menu() {
    local c
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "Root account" "Password: $(root_pw_state)   SSH: PermitRootLogin $(root_ssh_state)
Admins who can still sudo: $(root_admins | tr '\n' ' ')" \
            status   "Status - what is on now, explained (only shows)" \
            disable  "Disable root - password and SSH login off (recommended)" \
            pwlock   "Lock root password - SSH key login still works" \
            enable   "Enable root again - password and SSH (asks how)" \
            setpw    "Set root password - type a new one" \
            help     "Help - what does disabling root do?") || return
        case $c in
            status)  root_status_page ;;
            disable) root_disable ;;
            pwlock)  root_safety_check && run usermod -L root && root_done "Root password is locked." ;;
            enable)  root_enable ;;
            setpw)   local pw; pw=$(ask_new_password root) && set_password root "$pw" && root_done "Root password changed." ;;
            help)    help_root ;;
        esac
    done
}

root_done() {
    ui_msg "Root account" "$1

Now: password $(root_pw_state), SSH PermitRootLogin $(root_ssh_state)"
}

# root_set_ssh no|prohibit-password|yes|default
root_set_ssh() {
    local mode="$1" now
    if [[ $mode == default ]]; then ssh_apply "$ROOT_SSH_FILE" "" || return 1
    else ssh_apply "$ROOT_SSH_FILE" "PermitRootLogin $mode" || return 1; fi
    now=$(root_ssh_state)
    if [[ $mode != default && $now != "$mode" && $now != sshd-not-installed ]]; then
        ui_msg "SSH" "Written, but sshd still reports PermitRootLogin $now.
Another setting wins over it - check:
  grep -ri permitrootlogin /etc/ssh/sshd_config /etc/ssh/sshd_config.d/
(a 'Match' block or a line placed before the Include line)."
    fi
    return 0
}

root_disable() {
    root_safety_check || return
    ui_yesno "Disable root" "This will:
 - lock the root password (no password login, no 'su')
 - block root login over SSH (PermitRootLogin no)

Admins still get root with:  sudo -i
Undo any time with: Root account > ENABLE root again.

Continue?" || return
    usermod -L root 2>/dev/null; log "OK   usermod -L root"
    root_set_ssh no
    root_done "Root is disabled."
}

root_enable() {
    local m out
    m=$(UI_NOTAGS=1 ui_menu "Enable root" "How should root be allowed to log in?" \
        keys    "SSH with key only - unlock password, SSH by key (safer)" \
        full    "SSH with password - password login over SSH too (least safe)" \
        local   "No SSH - unlock password, root SSH stays blocked") || return
    out=$(usermod -U root 2>&1) && log "OK   usermod -U root"
    if [[ $(root_pw_state) != set ]]; then
        ui_yesno "Enable root" "Root has no password yet (normal on Ubuntu), so it cannot be unlocked.
${out:+$out
}
Set a root password now?" || return
        local pw; pw=$(ask_new_password root) && set_password root "$pw" || return
    fi
    case $m in
        keys)  root_set_ssh prohibit-password ;;
        full)  ui_yesno "Warning" "Allowing root password login over SSH is the #1 target of brute-force attacks. Continue?" \
                   && root_set_ssh yes ;;
        local) root_set_ssh no ;;
    esac
    root_done "Root is enabled."
}
