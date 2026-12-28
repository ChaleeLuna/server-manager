# shellcheck shell=bash
# =============================================================================
#  SSH Manager - port, login methods, root login, keys, sessions, hardening
# =============================================================================

source_module_files "$(dirname "${BASH_SOURCE[0]}")"

ssh_menu() {
    ssh_installed || { ui_msg "SSH Manager" "OpenSSH server is not installed on this machine."; return; }
    local c pw port pwtxt hd
    while :; do
        pw=$(ssh_effective passwordauthentication "$ADMIN")
        port=$(ssh_ports | xargs)
        [[ -f $SSH_PORT_PENDING ]] && port="$port - change waiting for test!"
        if [[ $pw == no ]]; then pwtxt="OFF (keys only)"; else pwtxt="ON - choose to turn it off"; fi
        if [[ -f $SSH_HARDEN_FILE ]]; then hd=ON; else hd=OFF; fi
        c=$(UI_NOTAGS=1 ui_menu "SSH Manager" "Port: $port   Password login: $pw   Root login: $(root_ssh_state)
Sessions now: $(ssh_sessions | wc -l)" \
            status   "Status - all SSH settings and protection (only shows)" \
            port     "Change SSH port - the old port stays open until you test" \
            password "Password login - now $pwtxt" \
            root     "Root login - over SSH, now: $(root_ssh_state)" \
            harden   "Hardening - recommended SSH settings, on / off (now $hd)" \
            help     "Help - SSH explained") || return
        case $c in
            status)   ssh_status_page ;;
            port)     ssh_port_menu ;;
            password) ssh_password_menu ;;
            root)     ssh_root_menu ;;
            harden)   ssh_harden ;;
            help)     ssh_help ;;
        esac
    done
}

ssh_help() {
    ui_text "Help: SSH" <<'EOF'
WHAT IS SSH
  The secure remote terminal you use to manage this server.
  Because it gives full access, it is the #1 target of attacks.

SAFE SSH IN 5 STEPS
  1. Keys:      add your public key (User Management > SSH keys)
                and test it.
  2. Keys only: turn password login off - bots cannot guess a key.
  3. No root:   block root login; use your own user + sudo.
  4. fail2ban:  bans IPs that keep failing (Security > fail2ban).
  5. Port:      optional - another port means far fewer bot
                attempts. It is not real protection by itself.

CHANGING THE PORT SAFELY
  Step 1 opens the new port next to the old one. You test a new
  login in another terminal. Step 2 closes the old port. The
  firewall, SELinux and fail2ban are updated automatically.
  Connect afterwards with:  ssh -p <port> user@server

ELSEWHERE
  Block a user from SSH .. User Management > Access control
  Who is connected ....... Live Status > Logged-in users

IF YOU ARE LOCKED OUT
  Use your hosting provider's web console (VNC / serial console)
  and delete /etc/ssh/sshd_config.d/0*-server-manager-*.conf
EOF
}

register_module "SSH Manager" "port, keys, login methods, sessions" ssh_menu
