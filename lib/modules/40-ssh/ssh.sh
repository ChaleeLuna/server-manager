# shellcheck shell=bash
# =============================================================================
#  40-ssh/ssh.sh - SSH server: status, port, password / root login, hardening,
#  sessions, blocked users
# =============================================================================

SSH_PORT_PENDING="$STATE_DIR/ssh-port-pending"      # "old new" while a port change waits for a test

ssh_installed() { command -v sshd >/dev/null || [[ -x /usr/sbin/sshd ]]; }
ssh_service()   { systemctl list-unit-files 2>/dev/null | grep -q '^ssh\.service' && echo ssh || echo sshd; }

# Restart (not reload) is needed for port changes. Existing sessions survive.
# Ubuntu 22.10+ may use socket activation (ssh.socket): its ports come from
# sshd_config through a generator on daemon-reload.
ssh_restart() {
    local sshd; sshd=$(command -v sshd || echo /usr/sbin/sshd)
    mkdir -p /run/sshd
    "$sshd" -t 2>"$TMP_FILE" || return 1
    if systemctl is-active --quiet ssh.socket 2>/dev/null; then
        systemctl daemon-reload && systemctl restart ssh.socket && systemctl restart ssh 2>/dev/null
    elif has_systemd; then
        systemctl restart "$(ssh_service)"
    else
        service ssh restart 2>/dev/null || service sshd restart
    fi
}

port_listening() { ss -H -tln 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$1\$"; }

ssh_status_page() {
    local u="${ADMIN:-root}" ci cm
    ci=$(ssh_effective clientaliveinterval "$u"); cm=$(ssh_effective clientalivecountmax "$u")
    [[ $ci =~ ^[0-9]+$ && $cm =~ ^[0-9]+$ ]] || { ci=0; cm=0; }
    {
        echo "SSH SERVER"
        echo "  Service        : $(has_systemd && systemctl is-active "$(ssh_service)" 2>/dev/null || echo unknown)"
        echo "  Port(s)        : $(ssh_ports | xargs)$([[ -f $SSH_PORT_PENDING ]] && echo "   (port change waiting for your test)")"
        echo "  Password login : $(ssh_effective passwordauthentication "$u")"
        echo "  Key login      : $(ssh_effective pubkeyauthentication "$u")"
        echo "  Root login     : $(ssh_effective permitrootlogin root)"
        echo "  Max tries      : $(ssh_effective maxauthtries "$u") per connection"
        echo "  Idle timeout   : $(( ci * cm )) s (0 = never)"
        echo "  Blocked users  : $(ssh_denied_list | xargs | sed 's/^$/none/')"
        echo
        echo "PROTECTION"
        echo "  Firewall       : $(ufw_active && echo "ON - SSH port $(firewall_state_for tcp "$(ssh_ports | head -n1)")" || echo OFF)"
        echo "  fail2ban       : $(f2b_running && echo "running, $(f2b_banned sshd | wc -l) IP(s) banned" || echo "not running")"
        echo
        echo "ACTIVE SESSIONS: $(ssh_sessions | wc -l)"
        ssh_sessions | awk -F'\t' '{printf "  %-12s from %-16s since %s\n", $2, $3, $4}'
        echo
        echo "RECOMMENDED: keys only, root login off, fail2ban on, firewall on."
    } | ui_text "SSH status"
}

# --- port ---------------------------------------------------------------------------
ssh_port_menu() {
    if [[ -f $SSH_PORT_PENDING ]]; then
        local old new c
        read -r old new <"$SSH_PORT_PENDING"
        c=$(UI_NOTAGS=1 ui_menu "SSH port change" "SSH now listens on BOTH $old (old) and $new (new).
Test in a NEW terminal:  ssh -p $new $ADMIN@$(hostname -I | awk '{print $1}')" \
            finish "It works - close the old port $old" \
            cancel "It does not work - go back to port $old only") || return
        case $c in
            finish) ssh_port_finish "$old" "$new" ;;
            cancel) ssh_port_cancel "$old" "$new" ;;
        esac
        return
    fi
    ssh_port_start
}

ssh_port_start() {
    local old new selinux=0
    old=$(ssh_ports | head -n1)
    new=$(ui_input "Change SSH port" "Current port: $old

A different port stops most automatic attacks (bots scan port 22).
Choose a port between 1024 and 65535 that nothing else uses.
Example: 2222") || return
    [[ $new =~ ^[0-9]+$ ]] && (( new >= 1 && new <= 65535 )) || { ui_msg "SSH port" "Invalid port '$new'."; return; }
    [[ $new == "$old" ]] && { ui_msg "SSH port" "SSH already uses port $new."; return; }
    port_listening "$new" && { ui_msg "SSH port" "Port $new is already used by another program."; return; }
    if (( new < 1024 && new != 22 )) && ! ui_yesno "SSH port" "Ports below 1024 are reserved for standard services. Use $new anyway?"; then
        return
    fi
    sestatus 2>/dev/null | grep -q 'enforcing' && selinux=1

    ui_yesno "Change SSH port" "Step 1 of 2:
 - SSH will listen on BOTH $old and $new
$(ufw_active && echo " - the firewall will allow $new/tcp")$( (( selinux )) && echo "
 - SELinux will allow SSH on $new")
 - your current session stays connected

Then you test a new login on port $new. Only after it works, step 2
closes port $old. Continue?" || return

    if (( selinux )); then
        command -v semanage >/dev/null || { ui_msg "SSH port" "SELinux is enforcing and 'semanage' is missing.
Install policycoreutils-python-utils first."; return; }
        semanage port -a -t ssh_port_t -p tcp "$new" 2>/dev/null || run semanage port -m -t ssh_port_t -p tcp "$new" || return
    fi
    ufw_active && run ufw allow "$new/tcp" comment 'SSH (new port)'
    if systemctl is-active --quiet firewalld 2>/dev/null; then
        firewall-cmd -q --permanent --add-port="$new/tcp" && firewall-cmd -q --reload
    fi

    ssh_ensure_include || return
    printf '# Managed by server-manager - SSH port\nPort %s\nPort %s\n' "$old" "$new" >"$SSH_PORT_FILE"
    if ! ssh_restart; then
        rm -f "$SSH_PORT_FILE"; ssh_restart
        ui_msg "SSH port" "sshd rejected the change - nothing changed:
$(cat "$TMP_FILE")"; return
    fi
    sleep 1
    if ! port_listening "$new"; then
        rm -f "$SSH_PORT_FILE"; ssh_restart
        ui_msg "SSH port" "SSH did not start listening on $new - change rolled back.
(Another 'Port' setting may win, or a socket unit overrides it.)"; return
    fi
    echo "$old $new" >"$SSH_PORT_PENDING"
    log "OK   ssh port: added $new (old $old kept until tested)"
    ui_msg "SSH port - step 1 done" "SSH now listens on $old AND $new.

KEEP THIS SESSION OPEN. In a new terminal run:
  ssh -p $new $ADMIN@$(hostname -I | awk '{print $1}')

Then come back: SSH Manager > Change SSH port > It works."
}

ssh_port_finish() { # old new
    local old="$1" new="$2" f
    ui_yesno "Close port $old" "Did the login on port $new work in another terminal?
After this, SSH only accepts port $new." || return
    printf '# Managed by server-manager - SSH port\nPort %s\n' "$new" >"$SSH_PORT_FILE"
    # comment out Port lines elsewhere so they do not keep the old port open
    for f in /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf; do
        [[ -f $f && $f != "$SSH_PORT_FILE" ]] || continue
        if grep -qE '^[[:space:]]*Port[[:space:]]' "$f"; then
            cp -a "$f" "$f.bak.$(date +%s)"
            sed -i -E 's/^([[:space:]]*Port[[:space:]].*)/# \1  # disabled by server-manager/' "$f"
        fi
    done
    if ! ssh_restart || ! { sleep 1; port_listening "$new"; }; then
        printf '# Managed by server-manager - SSH port\nPort %s\nPort %s\n' "$old" "$new" >"$SSH_PORT_FILE"; ssh_restart
        ui_msg "SSH port" "Something went wrong - both ports stay open.
$(cat "$TMP_FILE")"; return
    fi
    ufw_active && ufw delete allow "$old/tcp" >/dev/null 2>&1
    if systemctl is-active --quiet firewalld 2>/dev/null; then
        firewall-cmd -q --permanent --remove-port="$old/tcp"; firewall-cmd -q --reload
    fi
    if [[ -f $F2B_JAIL ]]; then
        sed -i "s/^port *=.*/port     = $new/" "$F2B_JAIL"; systemctl restart fail2ban 2>/dev/null
    fi
    rm -f "$SSH_PORT_PENDING"
    log "OK   ssh port changed $old -> $new"
    ui_msg "SSH port" "Done. SSH uses port $new only.
Connect with:  ssh -p $new user@server
(The firewall and fail2ban were updated.)"
}

ssh_port_cancel() { # old new
    local old="$1" new="$2"
    if [[ $old == 22 ]]; then rm -f "$SSH_PORT_FILE"
    else printf '# Managed by server-manager - SSH port\nPort %s\n' "$old" >"$SSH_PORT_FILE"; fi
    ssh_restart
    ufw_active && ufw delete allow "$new/tcp" >/dev/null 2>&1
    rm -f "$SSH_PORT_PENDING"
    log "OK   ssh port change cancelled, back to $old"
    ui_msg "SSH port" "Back to port $old only."
}

# --- login methods ----------------------------------------------------------------------
ssh_password_menu() {
    local v; v=$(ssh_effective passwordauthentication "$ADMIN")
    if [[ $v == no ]]; then
        ui_yesno "Password login" "Password login is OFF (keys only) - recommended.
Turn password login back ON?" || return
        ssh_apply "$SSH_AUTH_FILE" "" && ui_msg "SSH" "Password login is ON again."
    else
        ssh_password_off
    fi
}

ssh_password_off() {
    if [[ $ADMIN == root ]]; then
        ui_msg "Not safe" "You are logged in directly as root.
Log in with your own sudo user (with an SSH key) and run this again,
so this tool can check that YOU will still be able to log in."; return
    fi
    if ! is_sudo "$ADMIN"; then
        ui_msg "Not safe" "Your account '$ADMIN' has no sudo rights. Fix that first."; return
    fi
    if ! has_ssh_key "$ADMIN"; then
        ui_msg "Not safe" "Your account '$ADMIN' has no SSH key yet.
If password login is turned off now, you could not log in again.

Add your key first: User Management > SSH keys > Add a key
(paste ~/.ssh/id_ed25519.pub from YOUR computer), then test it."; return
    fi
    local nokey=() u
    while IFS='|' read -r u _; do
        is_banned "$u" || is_ssh_denied "$u" && continue
        [[ $(getent passwd "$u" | cut -d: -f7) == *nologin ]] && continue
        has_ssh_key "$u" || nokey+=("$u")
    done < <(collect_users)
    local warn=""
    (( ${#nokey[@]} )) && warn="
These users have NO SSH key and will lose SSH access:
  ${nokey[*]}
(Add keys for them first: User Management > SSH keys.)
"
    ui_yesno "SSH keys only" "Your account '$ADMIN' has $(count_ssh_keys "$ADMIN") SSH key(s) - good.
$warn
IMPORTANT: keep this session open and test a NEW SSH login with your key
in another terminal before you close it.

Turn off SSH password login now?" || return
    ssh_apply "$SSH_AUTH_FILE" "PasswordAuthentication no
KbdInteractiveAuthentication no" || return
    local v; v=$(ssh_effective passwordauthentication "$ADMIN")
    if [[ $v == no ]]; then
        ui_msg "Done" "SSH now accepts keys only. Test a new login now!"
    else
        ui_msg "Check" "Written, but sshd still reports PasswordAuthentication $v.
Another setting wins (e.g. a Match block). Check:
  grep -ri passwordauthentication /etc/ssh/"
    fi
}

ssh_root_menu() {
    local c
    c=$(UI_NOTAGS=1 ui_menu "Root login over SSH" "Now: PermitRootLogin $(root_ssh_state)
Full root account control: User Management > Root account." \
        no     "Block - root cannot log in over SSH (recommended)" \
        key    "Key only - root logs in with an SSH key, never a password" \
        reset  "Default - go back to the system default") || return
    case $c in
        no)    root_safety_check && root_set_ssh no && ui_msg "SSH" "Root cannot log in over SSH." ;;
        key)   root_set_ssh prohibit-password && ui_msg "SSH" "Root can log in with a key only." ;;
        reset) root_set_ssh default && ui_msg "SSH" "Root login uses the system default: $(root_ssh_state)." ;;
    esac
}

ssh_harden() {
    local cur
    if [[ -f $SSH_HARDEN_FILE ]]; then
        ui_yesno "Hardening" "Recommended hardening is ON:
$(grep -v '^#' "$SSH_HARDEN_FILE")

Remove it (back to defaults)?" && ssh_apply "$SSH_HARDEN_FILE" "" && ui_msg "SSH" "Hardening removed."
        return
    fi
    cur="MaxAuthTries $(ssh_effective maxauthtries "$ADMIN"), LoginGraceTime $(ssh_effective logingracetime "$ADMIN"), X11Forwarding $(ssh_effective x11forwarding "$ADMIN"), ClientAliveInterval $(ssh_effective clientaliveinterval "$ADMIN")"
    ui_yesno "SSH hardening" "Now: $cur

Recommended:
  MaxAuthTries 3          - 3 wrong tries, then disconnect
  LoginGraceTime 30       - 30 s to log in
  X11Forwarding no        - no remote GUI windows (rarely needed)
  ClientAliveInterval 300 - drop dead connections after
  ClientAliveCountMax 2     10 minutes without answer

Apply?" || return
    ssh_apply "$SSH_HARDEN_FILE" "MaxAuthTries 3
LoginGraceTime 30
X11Forwarding no
ClientAliveInterval 300
ClientAliveCountMax 2" && ui_msg "SSH" "Hardening applied. Existing sessions are not affected."
}

# --- sessions -----------------------------------------------------------------------------
# "tty<TAB>user<TAB>from<TAB>since" for remote sessions
ssh_sessions() { who | awk '$NF ~ /^\(/ {f = $NF; gsub(/[()]/, "", f); print $2 "\t" $1 "\t" f "\t" $3 " " $4}'; }


