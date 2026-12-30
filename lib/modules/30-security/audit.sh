# shellcheck shell=bash
# =============================================================================
#  30-security/audit.sh - Security audit: scans accounts & login settings, explains
#  every finding and offers a fix. Every fix checks first that it cannot lock
#  the admin out (e.g. SSH password login is only turned off when the admin's
#  own account has an SSH key).
# =============================================================================

INACTIVE_DAYS=90
DANGER_GROUPS="docker lxd incus disk"

SEC_IDS=(); SEC_LEVELS=(); SEC_TITLES=()
sec_add() { SEC_IDS+=("$1"); SEC_LEVELS+=("$2"); SEC_TITLES+=("$3"); }

sec_mark() { level_mark "$1"; }

# --- individual checks ------------------------------------------------------------
sec_empty_pw_users() { getent shadow | awk -F: '$2 == "" {print $1}'; }
# not the rules that belong there: root, deploy users, and the GitHub runner's own rule word
# for word (any other rule for it is still listed)
sec_nopasswd_users() {
    grep -rhE '^[[:space:]]*[^#%[:space:]@][^[:space:]]*[[:space:]].*NOPASSWD' /etc/sudoers /etc/sudoers.d 2>/dev/null \
        | grep -v '^[[:space:]]*Defaults' | grep -vE "$DEPLOY_RULE_RE" \
        | grep -vxF -f <(dp_sudoers_text) | awk '$1 != "root" {print $1}' | sort -u
}
sec_danger_list() { # -> "docker: a,b; lxd: c"
    local g m out=()
    for g in $DANGER_GROUPS; do
        m=$(getent group "$g" | cut -d: -f4)
        [[ -n $m ]] && out+=("$g: $m")
    done
    local IFS=';'; echo "${out[*]}" | sed 's/;/; /g'
}
sec_broken_admins() { # sudo users that cannot actually use sudo
    local u nopw
    nopw=" $(sec_nopasswd_users | tr '\n' ' ') "
    while IFS='|' read -r u _; do
        is_sudo "$u" || continue
        is_banned "$u" && continue
        pw_usable "$u" && continue
        [[ $nopw == *" $u "* ]] && continue
        echo "$u"
    done < <(collect_users)
}
sec_has_lastlog() { command -v lastlog >/dev/null || command -v lastlog2 >/dev/null; }
sec_inactive_users() {
    local cmd=(lastlog -b "$INACTIVE_DAYS") regular u home now
    command -v lastlog >/dev/null || cmd=(lastlog2 -b "$INACTIVE_DAYS")
    regular=" $(collect_users | cut -d'|' -f1 | tr '\n' ' ') "
    now=$(date +%s)
    "${cmd[@]}" 2>/dev/null | awk 'NR > 1 {print $1}' | while read -r u; do
        [[ $regular == *" $u "* ]] || continue
        is_banned "$u" && continue
        [[ $u == "$ADMIN" ]] && continue
        home=$(getent passwd "$u" | cut -d: -f6)
        # skip accounts created recently (never logged in yet, but new)
        [[ -d $home ]] && (( $(stat -c %W "$home" 2>/dev/null || echo 0) > now - INACTIVE_DAYS * 86400 )) && continue
        echo "$u"
    done
}
sec_open_homes() {
    local u home mode
    while IFS='|' read -r u _; do
        home=$(getent passwd "$u" | cut -d: -f6)
        [[ -d $home && $home == /home/* ]] || continue
        mode=$(stat -c %a "$home")
        (( ${mode: -1} != 0 )) && echo "$u"
    done < <(collect_users)
}
sec_has_sshd()    { command -v sshd >/dev/null || [[ -x /usr/sbin/sshd ]]; }
sec_f2b_running() { systemctl is-active --quiet fail2ban 2>/dev/null || pgrep -x fail2ban-server >/dev/null 2>&1; }

# --- scan -------------------------------------------------------------------------
sec_scan() {
    SEC_IDS=(); SEC_LEVELS=(); SEC_TITLES=()
    local l v
    l=$(getent passwd | awk -F: '$3 == 0 && $1 != "root" {print $1}' | xargs)
    if [[ -n $l ]]; then sec_add uid0 CRIT "Extra accounts with root power (UID 0): $l"
    else sec_add uid0 OK "Only root has UID 0"; fi

    l=$(sec_empty_pw_users | xargs)
    if [[ -n $l ]]; then sec_add emptypw CRIT "Accounts with an EMPTY password: $l"
    else sec_add emptypw OK "No account has an empty password"; fi

    if sec_has_sshd; then
        v=$(root_ssh_state)
        case $v in
            no) sec_add rootssh OK "Root cannot log in over SSH" ;;
            prohibit-password|forced-commands-only) sec_add rootssh WARN "Root can log in over SSH with a key" ;;
            *)  sec_add rootssh CRIT "Root can log in over SSH with a password" ;;
        esac
        v=$(ssh_effective passwordauthentication "$ADMIN")
        if [[ $v == no ]]; then sec_add sshpass OK "SSH accepts keys only (no passwords)"
        else sec_add sshpass WARN "SSH accepts passwords (target of guessing attacks)"; fi
        if sec_f2b_running; then sec_add f2b OK "fail2ban blocks password-guessing attacks"
        else sec_add f2b WARN "No protection against password guessing (fail2ban)"; fi
    fi

    if [[ $(root_pw_state) == set ]]; then sec_add rootpw WARN "Root has a password (console / su login possible)"
    else sec_add rootpw OK "Root password is locked"; fi

    l=$(sec_nopasswd_users | xargs)
    if [[ -n $l ]]; then sec_add nopasswd WARN "sudo WITHOUT password for: $l"
    else sec_add nopasswd OK "Every admin needs a password for sudo"; fi

    l=$(sec_danger_list)
    if [[ -n $l ]]; then sec_add danger WARN "Root-equivalent group members - $l"
    else sec_add danger OK "Nobody is in docker / lxd / disk"; fi

    l=$(sec_broken_admins | xargs)
    [[ -n $l ]] && sec_add broken INFO "Admins who cannot use sudo (no password): $l"

    if sec_has_lastlog; then
        l=$(sec_inactive_users | xargs)
        if [[ -n $l ]]; then sec_add inactive WARN "Not logged in for $INACTIVE_DAYS+ days: $l"
        else sec_add inactive OK "All accounts used in the last $INACTIVE_DAYS days"; fi
    else
        sec_add inactive INFO "Cannot check unused accounts (lastlog not installed)"
    fi

    l=$(sec_open_homes | xargs)
    if [[ -n $l ]]; then sec_add homes WARN "Home folders other users can read: $l"
    else sec_add homes OK "All home folders are private"; fi

    if ! in_container; then
        if ufw_active; then sec_add firewall OK "Firewall (UFW) is on"
        else sec_add firewall WARN "No firewall - every open port is reachable"; fi
    fi

    if autoupd_enabled; then sec_add autoupd OK "Security updates install automatically"
    elif [[ $(pkg_mgr) != none ]]; then sec_add autoupd WARN "Security updates are not installed automatically"; fi

    local n; n=$(security_updates_count)
    if (( n > 0 )); then sec_add secupd CRIT "$n security update(s) waiting to be installed"
    else sec_add secupd OK "No security updates waiting"; fi
}

sec_issue_count() { # run after sec_scan
    local n=0 l
    for l in "${SEC_LEVELS[@]}"; do [[ $l == CRIT || $l == WARN ]] && (( n++ )); done
    echo "$n"
}

# --- menu -------------------------------------------------------------------------
security_menu() {
    local c i lvl items n text
    while :; do
        sec_scan
        items=()
        for lvl in CRIT WARN INFO OK; do
            for i in "${!SEC_IDS[@]}"; do
                [[ ${SEC_LEVELS[i]} == "$lvl" ]] && items+=("${SEC_IDS[i]}" "$(sec_mark "$lvl") ${SEC_TITLES[i]}")
            done
        done
        n=$(sec_issue_count)
        if (( n )); then text="$n thing(s) to improve. Pick one to see why it matters and fix it."
        else text="All good - nothing to fix right now."; fi
        c=$(UI_NOTAGS=1 ui_menu "Security audit" "$text
[!!] fix now   [!] recommended   [i] info   [ok] fine" "${items[@]}") || return
        sec_detail "$c"
    done
}

sec_detail() {
    local id="$1" i lvl="" title="" action
    for i in "${!SEC_IDS[@]}"; do
        [[ ${SEC_IDS[i]} == "$id" ]] && { lvl=${SEC_LEVELS[i]}; title=${SEC_TITLES[i]}; }
    done
    { echo "$(sec_mark "$lvl") $title"; echo; sec_explain "$id"; } | ui_text "Security: $id"
    if [[ $lvl == OK ]]; then sec_undo "$id"; return; fi
    action=$(sec_fix_label "$id") || return
    ui_yesno "Fix: $id" "$action

Do it now?" && sec_fix "$id"
}

sec_explain() {
    case $1 in
        uid0) cat <<'EOF'
WHY IT MATTERS
  UID 0 means "is root". Any account with UID 0 has full control of
  the server, whatever its name. Attackers add such accounts as a
  back door.

WHAT TO DO
  If you did not create it on purpose, treat the server as
  compromised:
  check /etc/passwd, change the account's UID or delete it.
  This tool will not change it automatically.
EOF
        ;;
        emptypw) cat <<'EOF'
WHY IT MATTERS
  An empty password means anyone can log in as that user without
  typing anything (on the console, and over SSH if allowed).

FIX
  Lock those passwords. Set a real password later with
  Edit user > Reset password.
EOF
        ;;
        rootssh) cat <<'EOF'
WHY IT MATTERS
  Every attacker on the internet tries "root" first. If root can log
  in over SSH, one guessed password or leaked key = full control.

RECOMMENDED
  PermitRootLogin no. Admins log in with their own name and use
  sudo, so every action is logged under a real person. (Safety:
  refused unless another working admin account exists.)
EOF
        ;;
        rootpw) cat <<'EOF'
WHY IT MATTERS
  A root password can be used on the console and with "su". It is
  one more password that can be guessed or leaked.

RECOMMENDED
  Lock it. Admins still get root with:  sudo -i
  (Safety: refused unless another working admin account exists.)
EOF
        ;;
        sshpass) cat <<'EOF'
WHY IT MATTERS
  Bots try thousands of passwords per day against every SSH server.
  With password login off, only someone holding a private key can
  log in.

FIX
  PasswordAuthentication no  (written to /etc/ssh/sshd_config.d/
                             02-server-manager-auth.conf)
SAFETY CHECKS
  - refused if YOUR account has no SSH key (you would be locked out)
  - lists users without a key - they lose SSH access until they add
    one
  - keep this session open and test a new login in another terminal
UNDO
  Open this item again when it shows [ok].
EOF
        ;;
        f2b) cat <<'EOF'
WHY IT MATTERS
  Without protection a bot can try passwords forever. fail2ban
  watches the SSH log and blocks an IP address after repeated
  failures.

FIX
  Install fail2ban with an SSH rule: 5 failures in 10 minutes = that
  IP is blocked for 1 hour. Useful even with keys-only SSH (less log
  noise).
TIP
  Blocked yourself? From another IP or the console run:
    fail2ban-client set sshd unbanip <your-ip>
EOF
        ;;
        nopasswd) cat <<'EOF'
WHY IT MATTERS
  "sudo without password" means anyone who gets into that account
  (stolen key, open laptop) instantly has root - no second barrier.

FIX
  Rules made by this tool are changed to "sudo asks the user's
  password". Users without a password are skipped (they would lose
  sudo). Rules from other files (e.g. cloud-init) are listed for you
  to edit with visudo.
EOF
        ;;
        danger) cat <<'EOF'
WHY IT MATTERS
  Members of docker, lxd/incus or disk can become root without sudo
  (for example by starting a container that mounts the whole disk).
  Giving these groups = giving root.

FIX
  Tick the people who should stay; the others are removed from the
  group.
EOF
        ;;
        broken) cat <<'EOF'
WHAT IT MEANS
  These users are admins (sudo), but have no usable password, so
  sudo cannot ask them for one - sudo will fail for them. Often a
  default cloud user (e.g. "ubuntu") you no longer use.

WHAT TO DO
  Using it?  Edit user > Reset password.
  Not using it?  Ban it (Access control > Ban) or revoke its sudo.
EOF
        ;;
        inactive) cat <<'EOF'
WHY IT MATTERS
  Accounts nobody uses are forgotten: nobody notices if their
  password or key leaks. Former staff and test accounts are common
  back doors.

FIX
  Ban the ones you choose (lock + expire + nologin). Their files are
  kept and Access control > Unban restores them.
  Never logged in = also listed (unless the account is new).
EOF
        ;;
        firewall) cat <<'EOF'
WHY IT MATTERS
  Without a firewall every program that listens on a port can be
  reached from the internet - including databases and admin panels
  that were meant to be private.

FIX
  UFW: block everything coming in, then allow only what you need
  (SSH, web). SSH is allowed automatically before it is turned on.
EOF
        ;;
        autoupd) cat <<'EOF'
WHY IT MATTERS
  Most hacked servers run software with holes that were fixed long
  ago. Installing security updates automatically closes them within
  a day.

FIX
  Debian/Ubuntu: unattended-upgrades (security updates only).
  RHEL/Fedora: dnf-automatic with upgrade_type = security.
  The server is never rebooted automatically.
EOF
        ;;
        secupd) cat <<'EOF'
WHY IT MATTERS
  These updates fix known security holes. Attackers scan the
  internet for servers that have not installed them yet.

FIX
  Install them now. Only security fixes are installed; config files
  you changed are kept. Some may need a reboot to take effect.
EOF
        ;;
        homes) cat <<'EOF'
WHY IT MATTERS
  A home folder with mode 755 lets every other user on the server
  read its files: notes, scripts, config files with passwords.

FIX
  chmod 750 - only the owner (and their group) can enter.
  New users made with this tool already get 750.
EOF
        ;;
    esac
}

sec_fix_label() { # -> prints what the fix does; returns 1 if there is no automatic fix
    case $1 in
        emptypw)  echo "Lock the password of: $(sec_empty_pw_users | xargs)" ;;
        rootssh)  echo "Block root login over SSH (PermitRootLogin no)." ;;
        rootpw)   echo "Lock the root password (admins use: sudo -i)." ;;
        sshpass)  echo "Turn off SSH password login (keys only)." ;;
        f2b)      echo "Install fail2ban and enable the SSH rule (5 failures = 1 hour block)." ;;
        nopasswd) echo "Make sudo ask for a password (rules created by this tool)." ;;
        danger)   echo "Choose who stays in the root-equivalent groups." ;;
        inactive) echo "Choose unused accounts to BAN (undo: Unban)." ;;
        homes)    echo "Choose home folders to make private (chmod 750)." ;;
        firewall) echo "Open Firewall: turn it on (SSH is allowed first so you stay connected)." ;;
        autoupd)  echo "Install automatic SECURITY updates (no automatic reboot)." ;;
        secupd)   echo "Install the security updates now (output shown)." ;;
        *)        return 1 ;;
    esac
}

sec_fix() {
    local u g sel items=() done_list=()
    case $1 in
        emptypw)
            for u in $(sec_empty_pw_users); do run usermod -L "$u" && done_list+=("$u"); done
            ui_msg "Fixed" "Locked: ${done_list[*]:-nobody}" ;;
        rootssh)
            root_safety_check && root_set_ssh no && ui_msg "Fixed" "Root can no longer log in over SSH." ;;
        rootpw)
            root_safety_check && run usermod -L root && ui_msg "Fixed" "Root password is locked. Use: sudo -i" ;;
        sshpass)  ssh_password_off ;;
        firewall) firewall_menu ;;
        autoupd)  opt_fix_autoupd ;;
        secupd)   install_security_updates ;;
        f2b)      f2b_install ;;
        nopasswd) sec_fix_nopasswd ;;
        danger)
            for g in $DANGER_GROUPS; do
                [[ -n $(getent group "$g" | cut -d: -f4) ]] || continue
                items=()
                for u in $(getent group "$g" | cut -d: -f4 | tr ',' ' '); do items+=("$u" "$(user_flags "$u")" ON); done
                sel=$(ui_checklist "Members of $g" "$(group_desc "$g")
Untick the people who should NOT be in '$g':" "${items[@]}") || continue
                run gpasswd -M "$(echo "$sel" | grep -v '^$' | paste -sd,)" "$g"
            done
            ui_msg "Done" "Group members updated. Changes apply at the next login." ;;
        inactive)
            for u in $(sec_inactive_users); do items+=("$u" "$(user_flags "$u")" ON); done
            (( ${#items[@]} )) || { ui_msg "Inactive" "No unused accounts any more."; return; }
            sel=$(ui_checklist "Ban unused accounts" "Ticked accounts will be BANNED (files kept, undo with Unban):" "${items[@]}") || return
            for u in $sel; do do_ban "$u" "not used for $INACTIVE_DAYS+ days (security check)"; done_list+=("$u"); done
            ui_msg "Done" "Banned: ${done_list[*]:-nobody}" ;;
        homes)
            for u in $(sec_open_homes); do items+=("$u" "$(stat -c %a "$(getent passwd "$u" | cut -d: -f6)")" ON); done
            sel=$(ui_checklist "Private home folders" "Ticked home folders get chmod 750:" "${items[@]}") || return
            for u in $sel; do run chmod 750 "$(getent passwd "$u" | cut -d: -f6)" && done_list+=("$u"); done
            ui_msg "Done" "Now private: ${done_list[*]:-none}" ;;
    esac
}

sec_undo() { # offered for [ok] items that this tool changed
    case $1 in
        sshpass)
            [[ -f $SSH_AUTH_FILE ]] || return
            ui_yesno "Undo" "SSH password login was turned off by this tool.
Turn it back ON?" && ssh_apply "$SSH_AUTH_FILE" "" && ui_msg "Undo" "SSH accepts passwords again." ;;
        rootssh|rootpw)
            ui_msg "Root" "To enable root again use: User Management > Root account > ENABLE root." ;;
    esac
}

sec_fix_nopasswd() {
    local u items=() sel skipped=() changed=() other
    for u in $(sec_nopasswd_users); do
        [[ -f "$(sudoers_file "$u")" ]] && grep -q NOPASSWD "$(sudoers_file "$u")" && items+=("$u" "$(pw_usable "$u" && echo "has password" || echo "NO password - will be skipped")" ON)
    done
    if (( ${#items[@]} )); then
        sel=$(ui_checklist "sudo needs password" "Ticked users will have to type their password for sudo:" "${items[@]}") || return
        for u in $sel; do
            if pw_usable "$u"; then sudo_write "$u" "ALL=(ALL:ALL) ALL" && changed+=("$u"); else skipped+=("$u"); fi
        done
    fi
    other=$(grep -rlE 'NOPASSWD' /etc/sudoers /etc/sudoers.d 2>/dev/null | grep -v "^${SUDOERS_PREFIX}")
    ui_msg "sudo" "Changed: ${changed[*]:-none}
${skipped:+Skipped (no password - set one first with Reset password): ${skipped[*]}
}${other:+
Other NOPASSWD rules not made by this tool (edit with visudo):
$other}"
}
