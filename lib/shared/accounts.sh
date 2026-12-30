# shellcheck shell=bash
# =============================================================================
#  shared/accounts.sh - user/group status checks, pickers, group descriptions
# =============================================================================

BAN_DIR="$STATE_DIR/banned"
SUDOERS_PREFIX="/etc/sudoers.d/server-manager-"
# sudo ignores files in sudoers.d whose name contains a dot: john.doe -> john_doe
# server-manager-deploy is the GitHub runner's rule, so a user named deploy gets DEPLOY (no
# login name has capitals)
sudoers_file() { local n=${1//./_}; [[ $n != deploy ]] || n=DEPLOY; echo "$SUDOERS_PREFIX$n"; }

# accounts that can only deploy (users/deployuser.sh)
DEPLOY_GROUP="sm-deploy"
DU_COMMAND="/usr/local/lib/server-manager/deploy-only"

mkdir -p "$BAN_DIR"

SUDO_GROUP=""
for _g in sudo wheel admin; do
    if getent group "$_g" >/dev/null; then SUDO_GROUP="$_g"; break; fi
done
unset _g

# Accounts that must never be deleted / locked / banned from the user menus.
# (root has its own menu: Root account.)
is_protected() {
    [[ "$1" == "root" || "$(id -u "$1" 2>/dev/null)" == "0" || "$1" == "$ADMIN" ]]
}

guard() {
    if is_protected "$1"; then
        ui_msg "Not allowed" "'$1' is protected (root, UID 0, or the admin running this tool: $ADMIN).
To control root use: User Management > Root account."
        return 1
    fi
}

# --- status ----------------------------------------------------------------------
pw_hash()    { getent shadow "$1" | cut -d: -f2; }
is_locked()  { [[ "$(pw_hash "$1")" == '!'* ]]; }
is_banned()  { [[ -f "$BAN_DIR/$1" ]]; }
is_expired() {
    local e; e=$(getent shadow "$1" | cut -d: -f8)
    [[ -n $e ]] && (( e <= $(date +%s) / 86400 ))
}
# a sudo rule that allows the deploy of named apps and nothing else
DEPLOY_RULE_RE='^[^[:space:]]+ ALL=\(root\) NOPASSWD: [^ ,]+/server-manager\.sh --deploy [a-z][a-z0-9-]*(, [^ ,]+/server-manager\.sh --deploy [a-z][a-z0-9-]*)*$'
# sudo_file_admin <file>  - the rule in it makes an admin (the deploy of some apps does not)
sudo_file_admin() {
    [[ -f $1 ]] && grep -v '^#' "$1" | grep -qvE "$DEPLOY_RULE_RE"
}
is_sudo() {
    sudo_file_admin "$(sudoers_file "$1")" && return 0
    local g
    for g in sudo wheel admin; do
        id -nG "$1" 2>/dev/null | tr ' ' '\n' | grep -qx "$g" && return 0
    done
    return 1
}

is_deploy_user() {
    [[ $(getent passwd "$1" | cut -d: -f7) == "$DU_COMMAND" ]] ||
        id -nG "$1" 2>/dev/null | tr ' ' '\n' | grep -qx "$DEPLOY_GROUP"
}

user_flags() {
    local f=()
    is_sudo "$1"       && f+=(SUDO)
    is_deploy_user "$1" && f+=(DEPLOY)
    if is_banned "$1"; then f+=(BANNED)
    else
        is_locked "$1"  && f+=(LOCKED)
        is_expired "$1" && f+=(EXPIRED)
    fi
    is_ssh_denied "$1" && f+=(NO-SSH)
    (( ${#f[@]} )) || f=(active)
    local IFS=,; echo "${f[*]}"
}

status_legend() {
    cat <<'EOF'
STATUS  active  normal account       SUDO     admin (root rights)
        LOCKED  no password login    EXPIRED  past expiry date
        BANNED  banned by this tool  NO-SSH   blocked from SSH
        DEPLOY  can only deploy the apps chosen for it
EOF
}

# --- listing / pickers -------------------------------------------------------------
collect_users() { # -> name|uid|gecos
    getent passwd | awk -F: -v min="$(uid_min)" -v all="$SHOW_SYSTEM" \
        '($3 >= min && $3 < 65534) || all == "1" {print $1 "|" $3 "|" $5}' | sort -t'|' -k2 -n
}

# Should a group be shown in normal (non "show system") lists?
group_visible() { # name gid
    (( SHOW_SYSTEM == 1 )) && return 0
    (( $2 >= $(uid_min) && $2 < 65534 )) && return 0
    is_useful_group "$1"
}
is_useful_group() {
    [[ $1 =~ ^(sudo|wheel|admin|adm|docker|lxd|www-data|nginx|apache|users|staff|systemd-journal|video|audio|render|plugdev|dialout|netdev|kvm|libvirt|sambashare)$ ]]
}

# pick_user <title> [filter_fn] [message when nobody matches]
#   filter_fn <user> returns 0 to show the user. Only relevant users are listed,
#   so e.g. "Unban" shows banned users only, or says that nobody is banned.
pick_user() {
    local title="${1:-Select user}" filter="${2:-}" items=() name uid gecos
    local empty="${3:-No users found. (User Management > Show system accounts)}"
    while IFS='|' read -r name uid gecos; do
        [[ -n $filter ]] && ! "$filter" "$name" && continue
        items+=("$name" "$(printf 'uid=%-5s %-16s %s' "$uid" "$(user_flags "$name")" "${gecos%%,*}")")
    done < <(collect_users)
    if (( ${#items[@]} == 0 )); then
        ui_msg "$title" "$empty"; return 1
    fi
    ui_menu "$title" "Choose a user:" "${items[@]}"
}

# --- filters for pick_user ----------------------------------------------------------
pw_usable()     { local h; h=$(pw_hash "$1"); [[ -n $h && $h != '!'* && $h != '*'* ]]; }
f_modifiable()  { ! is_protected "$1"; }
f_lockable()    { f_modifiable "$1" && ! is_locked "$1" && ! is_banned "$1"; }
f_locked()      { is_locked "$1" && ! is_banned "$1"; }
f_bannable()    { f_modifiable "$1" && ! is_banned "$1"; }
f_banned()      { is_banned "$1"; }
f_ssh_allowed() { f_modifiable "$1" && ! is_ssh_denied "$1"; }
f_ssh_denied()  { is_ssh_denied "$1"; }
f_has_procs()   { f_modifiable "$1" && pgrep -u "$1" >/dev/null 2>&1; }
f_sudo()        { is_sudo "$1"; }
f_not_sudo()    { ! is_sudo "$1"; }


pick_group() { # [title]
    local title="${1:-Select group}" items=() name gid
    while IFS=: read -r name _ gid _; do
        group_visible "$name" "$gid" || continue
        items+=("$name" "$(printf 'gid=%-5s %s' "$gid" "$(group_desc "$name" "$gid")")")
    done < <(getent group | sort -t: -k3 -n)
    if (( ${#items[@]} == 0 )); then
        ui_msg "$title" "No groups found. (User Management > Show system accounts)"; return 1
    fi
    ui_menu "$title" "Choose a group:" "${items[@]}"
}

pick_shell() { # [current]
    local items=() s d seen=" "
    while read -r s; do
        [[ $s == /* && $seen != *" $s "* ]] || continue
        seen+="$s "
        case $s in
            */bash) d="Bash - standard interactive shell" ;;
            */zsh)  d="Zsh - interactive shell" ;;
            */fish) d="Fish - interactive shell" ;;
            */sh|*/dash) d="POSIX sh - minimal shell" ;;
            */nologin|*/false) d="NO LOGIN - account cannot open a shell" ;;
            */git-shell) d="Git only - for git push/pull accounts" ;;
            *) d="" ;;
        esac
        [[ $s == "${1:-}" ]] && d="$d  (current)"
        items+=("$s" "$d")
    done < <(cat /etc/shells 2>/dev/null; command -v nologin || echo /usr/sbin/nologin)
    ui_menu "Login shell" "Program started when the user logs in:" "${items[@]}"
}

# --- group descriptions --------------------------------------------------------------
# group_desc <name> [gid]  -> one-line explanation of what the group is for
group_desc() {
    local g="$1" gid="${2:-}"
    case $g in
        root)       echo "Superuser group - owns core system files" ;;
        sudo)       echo "ADMIN: members can run any command as root (sudo)" ;;
        wheel)      echo "ADMIN: members can use sudo / su (RHEL, Arch)" ;;
        admin)      echo "ADMIN: old Ubuntu admin group, gives sudo" ;;
        adm)        echo "Read system logs in /var/log" ;;
        "$DEPLOY_GROUP") echo "Can only deploy chosen apps over SSH (Add user > Deploy only)" ;;
        docker)     echo "Run Docker without sudo (= root-equivalent!)" ;;
        lxd|incus)  echo "Manage LXD/Incus containers (= root-equivalent!)" ;;
        disk)       echo "Raw access to disks (= root-equivalent!)" ;;
        shadow)     echo "Read /etc/shadow password hashes" ;;
        www-data|nginx|apache|http) echo "Web server - owns website files" ;;
        users)      echo "Generic group for normal users" ;;
        staff)      echo "Write to /usr/local (Debian)" ;;
        systemd-journal) echo "Read all logs with journalctl" ;;
        syslog)     echo "System log daemon (rsyslog)" ;;
        dialout)    echo "Use serial ports / modems / USB-serial" ;;
        cdrom)      echo "Use CD/DVD drives" ;;
        floppy)     echo "Use floppy drives" ;;
        tape)       echo "Use tape drives" ;;
        audio)      echo "Use sound devices" ;;
        video)      echo "Use video / GPU / webcam devices" ;;
        render)     echo "Use GPU render nodes (compute, transcoding)" ;;
        input)      echo "Read keyboards / mice directly" ;;
        plugdev)    echo "Mount removable devices (USB drives)" ;;
        netdev)     echo "Manage network interfaces (Wi-Fi, NetworkManager)" ;;
        dip)        echo "Dial-up / PPP connections" ;;
        kvm)        echo "Run virtual machines with KVM (/dev/kvm)" ;;
        libvirt|libvirtd) echo "Manage virtual machines (libvirt / virsh)" ;;
        sambashare) echo "Share folders over the network with Samba" ;;
        lpadmin)    echo "Manage printers" ;;
        lp)         echo "Printing system" ;;
        tty)        echo "Access terminals" ;;
        kmem)       echo "Read kernel memory (system use)" ;;
        utmp)       echo "Write login records (who / last)" ;;
        mail)       echo "Mail spool /var/mail" ;;
        crontab)    echo "Use the crontab command" ;;
        ssh|_ssh)   echo "Used internally by ssh-agent / sshd" ;;
        sshusers|ssh-users) echo "Allowed to log in over SSH (if sshd uses AllowGroups)" ;;
        messagebus) echo "D-Bus system message bus" ;;
        backup)     echo "Backup service account" ;;
        operator)   echo "Operator / backup tasks" ;;
        daemon|bin|sys|sync) echo "Legacy system owner group" ;;
        man)        echo "man page cache" ;;
        news|uucp|irc|list|gnats|proxy|voice|fax|sasl) echo "Legacy service group ($g)" ;;
        src)        echo "Write source code in /usr/src" ;;
        games)      echo "Games" ;;
        nogroup|nobody) echo "Unprivileged - owns nothing" ;;
        mysql|mariadb) echo "MySQL / MariaDB database service" ;;
        postgres)   echo "PostgreSQL database service" ;;
        redis)      echo "Redis service" ;;
        tcpdump|pcap|wireshark) echo "Capture network traffic" ;;
        polkitd|_polkitd) echo "PolicyKit authorization daemon" ;;
        systemd-*|_*) echo "Internal system service group" ;;
        *)
            [[ -z $gid ]] && gid=$(getent group "$g" | cut -d: -f3)
            if [[ -n $gid ]] && (( gid >= $(uid_min) && gid < 65534 )); then
                if getent passwd "$g" | awk -F: -v gid="$gid" '$4 == gid {f=1} END {exit !f}'; then
                    echo "Personal group of user '$g' (primary group)"
                else
                    echo "Custom group created by an admin"
                fi
            else
                echo "System group used by a service"
            fi ;;
    esac
}
