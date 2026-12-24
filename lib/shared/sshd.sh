# shellcheck shell=bash
# =============================================================================
#  shared/sshd.sh - sshd config helpers: drop-in files, test, reload, effective values
# =============================================================================

SSH_DENY_FILE="/etc/ssh/sshd_config.d/99-server-manager-deny.conf"     # DenyUsers
SSH_AUTH_FILE="/etc/ssh/sshd_config.d/02-server-manager-auth.conf"     # password login off
SSH_PORT_FILE="/etc/ssh/sshd_config.d/00-server-manager-port.conf"     # Port
SSH_HARDEN_FILE="/etc/ssh/sshd_config.d/03-server-manager-harden.conf" # hardening

ssh_denied_list() {
    [[ -f $SSH_DENY_FILE ]] && sed -n 's/^DenyUsers[[:space:]]*//p' "$SSH_DENY_FILE" | tr ' ' '\n' | grep -v '^$'
}

is_ssh_denied() { ssh_denied_list | grep -qx "$1"; }

ssh_ensure_include() {
    grep -Eqi '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/' /etc/ssh/sshd_config 2>/dev/null && return 0
    ui_yesno "SSH" "/etc/ssh/sshd_config does not load /etc/ssh/sshd_config.d/*.conf.
Add 'Include /etc/ssh/sshd_config.d/*.conf' at the top (a backup is kept)?" || return 1
    cp -a /etc/ssh/sshd_config "/etc/ssh/sshd_config.bak.$(date +%s)"
    sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
}

ssh_reload() {
    local sshd; sshd=$(command -v sshd || echo /usr/sbin/sshd)
    if [[ -x $sshd ]]; then
        mkdir -p /run/sshd
        "$sshd" -t 2>"$TMP_FILE" || return 1
    fi
    systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null \
        || service ssh reload 2>/dev/null || service sshd reload 2>/dev/null
    return 0
}

# Effective sshd setting for a user:  ssh_effective <keyword> [user]
ssh_effective() {
    local sshd; sshd=$(command -v sshd || echo /usr/sbin/sshd)
    [[ -x $sshd ]] || { echo "sshd-not-installed"; return; }
    mkdir -p /run/sshd
    "$sshd" -T -C "user=${2:-root},host=localhost,addr=127.0.0.1" 2>/dev/null \
        | awk -v k="$1" 'tolower($1) == k {$1 = ""; sub(/^ /, ""); if ($0 == "without-password") $0 = "prohibit-password"; print; f = 1}
                         END {if (!f) print "unknown"}'
}

# ssh_apply <file> <content>   (empty content = remove file)
# Writes an sshd drop-in, tests the config, reloads sshd, rolls back on error.
ssh_apply() {
    local f="$1" content="$2" backup had=0
    [[ -d /etc/ssh ]] || { ui_msg "SSH" "OpenSSH server config not found (/etc/ssh)."; return 1; }
    ssh_ensure_include || return 1
    mkdir -p "$(dirname "$f")"
    backup=$(mktemp)
    [[ -f $f ]] && { cp "$f" "$backup"; had=1; }

    if [[ -n $content ]]; then
        printf '# Managed by server-manager - do not edit by hand\n%s\n' "$content" >"$f"
        chmod 644 "$f"
    else
        rm -f "$f"
    fi

    if ssh_reload; then
        log "OK   sshd $f: ${content:-removed}"
        rm -f "$backup"; return 0
    fi
    if (( had )); then cp "$backup" "$f"; else rm -f "$f"; fi
    rm -f "$backup"
    log "FAIL sshd $f: config test failed, rolled back"
    ui_msg "SSH" "sshd config test failed - change rolled back:
$(cat "$TMP_FILE")"
    return 1
}

ssh_ports()     { local p; p=$(ssh_effective port root 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9]+$'); echo "${p:-22}"; }
