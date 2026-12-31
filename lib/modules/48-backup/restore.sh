# shellcheck shell=bash
# =============================================================================
#  48-backup/restore.sh - put each part of an opened backup back, through the
#  tool's own functions. Every step prints one line per thing:
#    "ok      <what>" / "skipped <what> - <why>" / "FAILED  <what> - <why>"
#  and goes on after a failure. Nothing on this server is deleted.
# =============================================================================

SB_HOST_TAKEN=${SB_HOST_TAKEN:-yes}     # yes = this server took the backup's hostname
# Functions that can show a screen (db_install, db_restore, swap_create, docker_install)
# write it to stderr (>&2): ui_text and run_visible draw on stdout, which the callers
# capture as result lines - a hidden screen would wait for a key nobody knows to press.

_sb_ok()   { printf 'ok      %s\n' "$1"; }
_sb_skip() { printf 'skipped %s - %s\n' "$1" "$2"; }
_sb_bad()  { printf 'FAILED  %s - %s\n' "$1" "$2"; SB_STEP_RC=1; }

_sb_valid_host() { [[ $1 =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$ && ${#1} -le 253 ]]; }

# sb_server_in_use  - this server already has its own settings or a database
sb_server_in_use() {
    [[ -n $(find "$CONF_DIR" -mindepth 1 -maxdepth 1 ! -name rclone.conf ! -name backup.key ! -name backup.conf \
            -print -quit 2>/dev/null) ]] && return 0
    [[ -n $(find "$DB_DATA" -mindepth 1 -print -quit 2>/dev/null) ]]
}

# sb_save_current  - this server's settings as they are now; prints the file
sb_save_current() {
    local f="$SB_SAVE_DIR/before-restore-$(date +%F_%H%M%S).tar.gz"
    mkdir -p "$SB_SAVE_DIR"; chmod 700 "$SB_SAVE_DIR"
    ( umask 077; tar -czf "$f" -C "$CONF_DIR" . 2>/dev/null ) || return 1
    chmod 600 "$f"; printf '%s\n' "$f"
}

# sb_restore_hostname <dir> yes|no  - yes: this server takes the backup's name
sb_restore_hostname() {
    local old; old=$(sb_manifest "$1" HOST)
    if [[ $2 != yes ]]; then SB_HOST_TAKEN=no; _sb_skip "hostname" "kept $(hostname)"; return 0; fi
    SB_HOST_TAKEN=yes
    [[ $old == "$(hostname)" ]] && { _sb_ok "hostname $old (already)"; return 0; }
    _sb_valid_host "$old" || { _sb_bad "hostname" "the backup's name '$old' is not valid"; return 1; }
    if hostname_set "$old"; then _sb_ok "hostname $old"; else _sb_bad "hostname $old" "could not set it"; fi
}

# sb_restore_tool <dir> <key> <with_db 0|1>
sb_restore_tool() {
    local d=$1 key with_db=$3 keep="" f old new
    SB_STEP_RC=0
    key=$(sb_key_norm "$2")
    [[ -d $d/tool ]] || { _sb_skip "settings of this tool" "not in the backup"; return 0; }
    mkdir -p "$CONF_DIR"; chmod 700 "$CONF_DIR"
    if db_drive_ready; then keep=$(mktemp); cp -p "$DB_RCLONE_CONF" "$keep"; fi
    for f in "$d"/tool/* "$d"/tool/.[!.]*; do
        [[ -e $f ]] || continue
        [[ ${f##*/} == postgres && $with_db != 1 ]] && continue
        [[ ${f##*/} == backup.key ]] && continue
        cp -a "$f" "$CONF_DIR/" || _sb_bad "settings: ${f##*/}" "could not copy"
    done
    if [[ -n $keep ]]; then cp -p "$keep" "$DB_RCLONE_CONF"; rm -f "$keep"; fi
    find "$CONF_DIR" -type d -exec chmod 700 {} + ; find "$CONF_DIR" -type f -exec chmod 600 {} +
    ( umask 077; printf '%s\n' "$key" >"$SB_KEY" ); chmod 600 "$SB_KEY"
    if [[ -f $d/state/deploy-history.log ]]; then mkdir -p "$STATE_DIR"; cp -p "$d/state/deploy-history.log" "$STATE_DIR/"; fi
    _sb_ok "settings of this tool"

    old=$(sb_manifest "$d" HOST); new=$(hostname)
    if [[ $SB_HOST_TAKEN == no && $old != "$new" && -f $DB_CONF ]]; then
        sed -i "s|^DB_DRIVE_DIR=server-manager/$old/|DB_DRIVE_DIR=server-manager/$new/|" "$DB_CONF"
        _sb_ok "Database Drive folder now server-manager/$new/postgres"
    fi

    # timers the restored settings ask for
    if [[ $(sb_manifest "$d" ALERTS) == on ]]; then
        if alerts_enable >/dev/null 2>&1; then _sb_ok "Alerts on"; else _sb_bad "Alerts" "could not turn them on"; fi
    fi
    if [[ $with_db == 1 && -f $DB_CONF ]]; then
        db_load
        if [[ $DB_SCHEDULE != off ]]; then
            if db_schedule_set "$DB_SCHEDULE" >/dev/null 2>&1; then _sb_ok "Database backup daily at $DB_SCHEDULE"
            else _sb_bad "Database backup schedule" "could not set $DB_SCHEDULE"; fi
        fi
    fi
    sb_load
    if [[ $SB_SCHEDULE != off ]]; then
        if sb_schedule_set "$SB_SCHEDULE" >/dev/null 2>&1; then _sb_ok "Server backup daily at $SB_SCHEDULE"
        else _sb_bad "Server backup schedule" "could not set $SB_SCHEDULE"; fi
    fi
    return $SB_STEP_RC
}

# ---- users ----------------------------------------------------------------------------
_sb_home() { getent passwd "$1" | cut -d: -f6; }

# _sb_add_keys <user> <keys file>  - appends the key lines the user does not have yet
_sb_add_keys() {
    local u=$1 src=$2 home dst line n=0
    home=$(_sb_home "$u"); home=${home:-/home/$u}
    dst="$SB_ROOT$home/.ssh/authorized_keys"
    mkdir -p "$(dirname "$dst")"; touch "$dst"
    while IFS= read -r line; do
        [[ -z $line ]] && continue
        grep -qxF -- "$line" "$dst" || { printf '%s\n' "$line" >>"$dst"; n=$(( n + 1 )); }
    done <"$src"
    chmod 700 "$(dirname "$dst")"; chmod 600 "$dst"
    chown -R "$u:" "$(dirname "$dst")" 2>/dev/null
    echo "$n"
}

# sb_restore_users <dir>  - missing groups and users (same password), SSH keys added, sudo files
sb_restore_users() {
    local d=$1 name shell gecos hash groups g members m keep n f
    SB_STEP_RC=0
    [[ -f $d/users/users.txt ]] || { _sb_skip "users" "not in the backup"; return 0; }
    while IFS='|' read -r g members; do
        [[ $g =~ ^[a-z_][a-z0-9_-]*$ ]] || continue
        getent group "$g" >/dev/null 2>&1 && continue
        if groupadd "$g" >/dev/null 2>&1; then _sb_ok "group $g"; else _sb_bad "group $g" "groupadd failed"; fi
    done <"$d/users/groups.txt"
    while IFS='|' read -r name shell gecos hash groups; do
        [[ $name =~ ^[a-z_][a-z0-9_-]*$ ]] || continue
        if getent passwd "$name" >/dev/null 2>&1; then
            n=0; [[ -f $d/users/keys/$name ]] && n=$(_sb_add_keys "$name" "$d/users/keys/$name")
            _sb_ok "user $name (already here, password kept, $n key(s) added)"
            continue
        fi
        keep=""
        for g in ${groups//,/ }; do getent group "$g" >/dev/null 2>&1 && keep+="${keep:+,}$g"; done
        if ! useradd -m -s "${shell:-/bin/bash}" -c "$gecos" ${keep:+-G "$keep"} "$name" >/dev/null 2>&1; then
            _sb_bad "user $name" "useradd failed"; continue
        fi
        # the hash goes on stdin, never on a command line
        [[ -n $hash ]] && { printf '%s:%s\n' "$name" "$hash" | chpasswd -e >/dev/null 2>&1 || _sb_bad "password of $name" "chpasswd failed"; }
        [[ -f $d/users/keys/$name ]] && _sb_add_keys "$name" "$d/users/keys/$name" >/dev/null
        _sb_ok "user $name"
    done <"$d/users/users.txt"
    while IFS='|' read -r g members; do
        for m in ${members//,/ }; do
            getent passwd "$m" >/dev/null 2>&1 || continue
            id -nG "$m" 2>/dev/null | tr ' ' '\n' | grep -qx -- "$g" || gpasswd -a "$m" "$g" >/dev/null 2>&1
        done
    done <"$d/users/groups.txt"
    for f in "$d"/users/sudo/server-manager-*; do
        [[ -f $f ]] || continue
        if visudo -cf "$f" >/dev/null 2>&1; then
            mkdir -p "$SB_ROOT/etc/sudoers.d"
            cp "$f" "$SB_ROOT/etc/sudoers.d/${f##*/}" && chmod 440 "$SB_ROOT/etc/sudoers.d/${f##*/}"
            _sb_ok "sudo ${f##*/}"
        else
            _sb_bad "sudo ${f##*/}" "visudo refused it"
        fi
    done
    return $SB_STEP_RC
}

# ---- system -------------------------------------------------------------------------
_sb_have_docker() { _dk_have_cmd; }
# _sb_safe_admin [denied names]  - a non-root user with sudo and an SSH key exists on this
# server (and is not one of the names this restore is about to deny)
_sb_safe_admin() {
    local name x uid gid gecos home shell deny=" ${1:-} "
    while IFS=: read -r name x uid gid gecos home shell; do
        [[ $uid =~ ^[0-9]+$ ]] && (( uid >= 1000 && uid <= 59999 )) || continue
        [[ $deny == *" $name "* ]] && continue
        [[ -s $SB_ROOT$home/.ssh/authorized_keys ]] || continue
        id -nG "$name" 2>/dev/null | tr ' ' '\n' | grep -qxE 'sudo|admin|wheel' && return 0
        sudo_file_admin "$SB_ROOT$(sudoers_file "$name")" && return 0
    done < <(getent passwd)
    return 1
}

# _sb_ssh_put <src> <name> <what>  - copy into sshd_config.d; taken back out (old one put
# back) when sshd -t refuses it
_sb_ssh_put() {
    local src=$1 dst="$SB_ROOT/etc/ssh/sshd_config.d/$2" old=""
    mkdir -p "${dst%/*}" "$SB_ROOT/run/sshd"
    [[ -f $dst ]] && { old=$(mktemp); cp -p "$dst" "$old"; }
    cp "$src" "$dst"; chmod 644 "$dst"
    if sshd -t >/dev/null 2>&1; then _sb_ok "$3"; SB_SSH_CHANGED=1; [[ -n $old ]] && rm -f "$old"; return 0; fi
    if [[ -n $old ]]; then mv -f "$old" "$dst"; else rm -f "$dst"; fi
    _sb_bad "SSH $2" "sshd -t refused it"
}

# _sb_deny_list <dir> <deny file>  - the DenyUsers names to keep: never the user running the
# restore, only names the backup's users had
_sb_deny_list() {
    local me=${SUDO_USER:-${ADMIN:-root}} u keep=""
    while read -r u; do
        [[ -z $u || $u == "$me" ]] && continue
        grep -q "^$u|" "$1/users/users.txt" 2>/dev/null || continue
        keep+="${keep:+ }$u"
    done < <(sed -n 's/^DenyUsers[[:space:]]*//p' "$2" | tr ' \t' '\n\n')
    printf '%s' "$keep"
}

# _sb_ssh_port <src> <name>  - the backup's port, with the ports SSH uses now kept open too,
# so a port that does not come up never locks anyone out. Restarted (Ubuntu's ssh.socket
# needs that), then checked; put back when sshd does not listen on it.
_sb_ssh_port() {
    local src=$1 name=$2 new cur p tmp dst="$SB_ROOT/etc/ssh/sshd_config.d/$2" missing=""
    new=$(awk 'tolower($1) == "port" {print $2}' "$src" | paste -sd' ' -)
    cur=$(ssh_ports | paste -sd' ' -)
    tmp=$(mktemp)
    { echo "# Managed by server-manager (restored: $new, kept: $cur)"
      for p in $new $cur; do echo "Port $p"; done | awk '!seen[$0]++'; } >"$tmp"
    _sb_ssh_put "$tmp" "$name" "SSH port file" >/dev/null || { rm -f "$tmp"; _sb_bad "SSH port $new" "sshd -t refused it"; return 1; }
    rm -f "$tmp"
    ssh_restart >/dev/null 2>&1
    for p in $new; do port_listening "$p" || missing+=" $p"; done
    if [[ -n $missing ]]; then
        rm -f "$dst"; ssh_restart >/dev/null 2>&1
        _sb_bad "SSH port $new" "sshd did not listen on$missing - SSH stays on $cur"; return 1
    fi
    if [[ " $new " == *" $cur "* ]]; then _sb_ok "SSH port $new"
    else _sb_ok "SSH port $new - $cur stays open too; once you can log in on $new, close it: SSH Manager > Change SSH port"; fi
}

_sb_restore_ssh() {
    local d=$1 f n p keep="" deny
    SB_SSH_CHANGED=""
    deny=$(ls "$d"/system/files/etc/ssh/sshd_config.d/99-*-deny.conf 2>/dev/null | head -n1)
    [[ -n $deny ]] && keep=$(_sb_deny_list "$d" "$deny")
    for f in "$d"/system/files/etc/ssh/sshd_config.d/*; do
        [[ -f $f ]] || continue
        n=${f##*/}
        case $n in
            00-*-port.conf)
                p=$(awk 'tolower($1) == "port" {print $2}' "$f" | paste -sd' ' -)
                if "${SB_ASK_PORT:-ui_yesno}" "Restore" "The backup moves SSH to port $p.
Make sure your cloud provider's firewall lets port $p in, or you will be locked out.
Move SSH to port $p?"; then _sb_ssh_port "$f" "$n"
                else _sb_skip "SSH port $p" "you said no"; fi ;;
            01-*-root.conf|02-*-auth.conf)
                local what="SSH root login off"; [[ $n == 02-* ]] && what="SSH password login off"
                if _sb_safe_admin "$keep"; then _sb_ssh_put "$f" "$n" "$what"
                else _sb_skip "$what" "no user with sudo and an SSH key yet - you could be locked out"; fi ;;
            99-*-deny.conf)
                if [[ -z $keep ]]; then _sb_skip "SSH DenyUsers" "nobody left to deny on this server"
                else
                    local tmp; tmp=$(mktemp); printf '# Managed by server-manager\nDenyUsers %s\n' "$keep" >"$tmp"
                    _sb_ssh_put "$tmp" "$n" "SSH DenyUsers $keep"; rm -f "$tmp"
                fi ;;
            *) _sb_ssh_put "$f" "$n" "SSH $n" ;;
        esac
    done
    [[ -n $SB_SSH_CHANGED ]] && ssh_reload >/dev/null 2>&1
    return 0
}

# sb_restore_system <dir>  - time zone, swap, this tool's drop-in files, SSH (guarded)
sb_restore_system() {
    local d=$1 tz mb f p sysctl="" journald="" sysconf="" f2b=""
    SB_STEP_RC=0; SB_HELD_DAEMON_JSON=""
    [[ -d $d/system ]] || { _sb_skip "system settings" "not in the backup"; return 0; }
    tz=$(sed -n 's/^TZ=//p' "$d/system/settings.txt" 2>/dev/null)
    if [[ -n $tz ]]; then
        if timedatectl set-timezone "$tz" >/dev/null 2>&1; then _sb_ok "time zone $tz"; else _sb_bad "time zone $tz" "timedatectl failed"; fi
    fi
    mb=$(sed -n 's/^SWAP_MB=//p' "$d/system/settings.txt" 2>/dev/null)
    if [[ $mb =~ ^[0-9]+$ ]]; then
        if (( $(awk 'NR > 1' "$SB_PROC_SWAPS" 2>/dev/null | wc -l) )); then _sb_skip "swap ${mb} MB" "swap is already on"
        elif swap_create "$mb" >&2; then _sb_ok "swap ${mb} MB"
        else _sb_bad "swap ${mb} MB" "could not create it"; fi
    fi
    while IFS= read -r f; do
        p=${f#"$d/system/files"}
        case $p in
            /etc/ssh/sshd_config.d/*) continue ;;
            /etc/docker/daemon.json)
                if _sb_have_docker; then
                    mkdir -p "$SB_ROOT/etc/docker"; cp "$f" "$SB_ROOT$p"
                    systemctl restart docker >/dev/null 2>&1; _sb_ok "Docker log limit"
                else SB_HELD_DAEMON_JSON=$f; _sb_skip "Docker log limit" "Docker is not installed yet (done with the database or tunnel)"; fi
                continue ;;
            /etc/sysctl.d/*) sysctl=1 ;;
            /etc/systemd/journald.conf.d/*) journald=1 ;;
            /etc/systemd/*) sysconf=1 ;;
            /etc/fail2ban/*) f2b=1 ;;
        esac
        mkdir -p "$SB_ROOT$(dirname "$p")"
        if cp "$f" "$SB_ROOT$p"; then _sb_ok "$p"; else _sb_bad "$p" "could not copy"; fi
    done < <(find "$d/system/files" -type f 2>/dev/null | sort)
    [[ -n $sysctl ]] && sysctl --system >/dev/null 2>&1
    [[ -n $sysconf ]] && systemctl daemon-reload >/dev/null 2>&1
    [[ -n $journald ]] && systemctl restart systemd-journald >/dev/null 2>&1
    if [[ -n $f2b ]]; then
        if ! command -v fail2ban-client >/dev/null 2>&1; then
            sb_apt_install fail2ban || _sb_bad "fail2ban" "could not install it"
        fi
        systemctl restart fail2ban >/dev/null 2>&1
    fi
    _sb_restore_ssh "$d"
    return $SB_STEP_RC
}

# ---- firewall -----------------------------------------------------------------------
sb_restore_firewall() {
    local d=$1 f p
    SB_STEP_RC=0
    [[ -d $d/firewall ]] || { _sb_skip "firewall" "not in the backup"; return 0; }
    if ! _ufw_have; then
        sb_apt_install ufw && _ufw_have ||
            { _sb_bad "firewall" "could not install ufw"; return 1; }
    fi
    mkdir -p "$SB_ROOT/etc/ufw" "$SB_ROOT/etc/default"
    for f in user.rules user6.rules ufw.conf; do
        [[ -f $d/firewall/$f ]] && cp "$d/firewall/$f" "$SB_ROOT/etc/ufw/$f" && chmod 640 "$SB_ROOT/etc/ufw/$f"
    done
    [[ -f $d/firewall/default-ufw ]] && cp "$d/firewall/default-ufw" "$SB_ROOT/etc/default/ufw"
    for p in $(ssh_ports); do ufw allow "$p/tcp" >/dev/null 2>&1; done   # SSH first, always
    if grep -q '^ENABLED=yes' "$d/firewall/ufw.conf" 2>/dev/null; then
        if ufw --force enable >/dev/null 2>&1; then _sb_ok "firewall rules, firewall on"; else _sb_bad "firewall" "ufw enable failed"; fi
    else
        ufw reload >/dev/null 2>&1; _sb_ok "firewall rules (firewall stays off)"
    fi
    return $SB_STEP_RC
}

# ---- Docker, databases, tunnel --------------------------------------------------------
# _sb_docker_on <what>  - Docker installed and running, the held daemon.json written
_sb_docker_on() {
    if ! _sb_have_docker && ! docker_install "Restore" "Server backup > Restore" >&2; then
        _sb_bad "$1" "Docker is not installed"; return 1
    fi
    if [[ -n ${SB_HELD_DAEMON_JSON:-} && -f $SB_HELD_DAEMON_JSON ]]; then
        mkdir -p "$SB_ROOT/etc/docker"; cp "$SB_HELD_DAEMON_JSON" "$SB_ROOT/etc/docker/daemon.json"
        systemctl restart docker >/dev/null 2>&1
        _sb_ok "Docker log limit"; SB_HELD_DAEMON_JSON=""
    fi
    return 0
}

# sb_restore_db <dir>  - PostgreSQL from the restored settings (or a fresh install), roles, databases
sb_restore_db() {
    local d=$1 f n
    SB_STEP_RC=0
    [[ -d $d/db ]] || { _sb_skip "databases" "not in the backup"; return 0; }
    _sb_docker_on "databases" || return 1
    if db_installed; then
        db_load
        docker network inspect "$DB_NET" >/dev/null 2>&1 || docker network create "$DB_NET" >/dev/null 2>&1
        mkdir -p "$DB_DATA"; db_compose_text >"$DB_COMPOSE"     # the old server may have had another folder
        if db_compose up -d >/dev/null 2>&1 && db_wait_healthy; then _sb_ok "PostgreSQL ($DB_IMAGE)"
        else _sb_bad "databases" "PostgreSQL did not start - see: docker logs $DB_CT"; return 1; fi
    else
        db_install >&2 || { _sb_bad "databases" "PostgreSQL could not be installed"; return 1; }
        _sb_ok "PostgreSQL installed"
    fi
    if [[ -f $d/db/_roles.sql ]]; then
        docker exec -i "$DB_CT" psql -U postgres -q <"$d/db/_roles.sql" >/dev/null 2>&1   # "already exists" is fine
        _sb_ok "database users (roles)"
    fi
    for f in "$d"/db/*.dump; do
        [[ -f $f ]] || continue
        n=${f##*/}; n=${n%.dump}
        db_valid_name "$n" || { _sb_bad "database $n" "not a valid name"; continue; }
        if db_restore "$f" "$n" >&2; then _sb_ok "database $n"; else _sb_bad "database $n" "restore failed - see Database > Restore"; fi
    done
    return $SB_STEP_RC
}

# sb_restore_tunnel  - starts cloudflared from the restored Cloudflare settings
sb_restore_tunnel() {
    SB_STEP_RC=0
    dp_cf_ready 2>/dev/null && [[ -f $DP_CFD_DIR/compose.yml ]] ||
        { _sb_skip "Cloudflare tunnel" "Cloudflare was not connected"; return 0; }
    _sb_docker_on "Cloudflare tunnel" || return 1
    docker network inspect "$DP_WEB_NET" >/dev/null 2>&1 || docker network create "$DP_WEB_NET" >/dev/null 2>&1
    if dp_cfd_compose up -d >/dev/null 2>&1; then _sb_ok "Cloudflare tunnel"
    else _sb_bad "Cloudflare tunnel" "it did not start - see: docker logs $DP_CFD_CT"; fi
    return $SB_STEP_RC
}

# sb_todo_text <results>  - what the owner still does by hand; saved to restore-todo.txt
sb_todo_text() {
    local results=$1 a private="" apps=()
    for a in $(dp_list_apps 2>/dev/null); do
        apps+=("$a")
        grep -qE '^(APP_MODE=private$|APP_SITE=[^|]*\|[^|]*\|private\|)' "$DP_APPS_DIR/$a/app.conf" 2>/dev/null && private=1
    done
    {
        echo "Still to do by hand:"
        echo
        [[ -n $private ]] && echo "- Tailscale: Deploy > Tailscale > Log in (private apps need it)."
        for a in "${apps[@]}"; do
            echo "- $a: Deploy > Apps > Edit app > Runner - install it again (a new token from GitHub), then push or re-run the workflow to deploy it."
        done
        (( ${#apps[@]} )) && echo "- Public apps answer once they are deployed again."
        [[ -f $CONF_DIR/web.conf ]] && echo "- Website: Website > Turn on (after Tailscale is logged in)."
        echo "- App data in Docker volumes was not in the backup."
        if grep -q '^FAILED' <<<"$results"; then
            echo; echo "These steps FAILED:"; grep '^FAILED' <<<"$results"
        fi
        echo
        echo "Turn the old server off once this one works: two servers with the same Telegram bot and Drive folder both send alerts and both upload backups."
    } | tee "$STATE_DIR/restore-todo.txt"
}
