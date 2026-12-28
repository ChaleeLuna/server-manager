# shellcheck shell=bash
# =============================================================================
#  48-backup/collect.sh - writes each part of a server backup into a work folder:
#  manifest, tool/, state/, users/, system/, firewall/, db/
# =============================================================================

# this tool's own files in /etc (globs allowed); only those that exist are saved
SB_SYSTEM_FILES=(
    "/etc/sysctl.d/90-server-manager-*.conf"
    /etc/modules-load.d/server-manager-bbr.conf
    /etc/security/limits.d/90-server-manager.conf
    /etc/systemd/system.conf.d/90-server-manager.conf
    /etc/systemd/journald.conf.d/90-server-manager.conf
    /etc/systemd/resolved.conf.d/90-server-manager-dns.conf
    "/etc/ssh/sshd_config.d/*-server-manager-*.conf"
    /etc/fail2ban/jail.d/server-manager-sshd.local
    /etc/docker/daemon.json
)
SB_SKIP_USERS=" gh-runner nobody "

# sb_manifest <dir> <KEY>  - one value from <dir>/manifest
sb_manifest() { sed -n "s/^$2=//p" "$1/manifest" 2>/dev/null | head -n1; }

_ufw_have() { command -v ufw >/dev/null 2>&1; }

_sb_collect_tool() {
    local w=$1 f
    [[ -d $CONF_DIR ]] || return 1
    mkdir -p "$w/tool"
    for f in "$CONF_DIR"/* "$CONF_DIR"/.[!.]*; do
        [[ -e $f && ${f##*/} != backup.key ]] && cp -a "$f" "$w/tool/"
    done
    return 0
}

_sb_collect_state() {
    [[ -f $STATE_DIR/deploy-history.log ]] || return 1
    mkdir -p "$1/state"; cp -p "$STATE_DIR/deploy-history.log" "$1/state/"
}

_sb_collect_users() {
    local w=$1 name x uid gid gecos home shell hash groups own g members any=""
    mkdir -p "$w/users/keys" "$w/users/sudo"
    : >"$w/users/users.txt"; : >"$w/users/groups.txt"
    while IFS=: read -r name x uid gid gecos home shell; do
        [[ $uid =~ ^[0-9]+$ ]] && (( uid >= 1000 && uid <= 59999 )) || continue
        [[ $SB_SKIP_USERS == *" $name "* ]] && continue
        hash=$(awk -F: -v u="$name" '$1 == u {print $2}' "$SB_ROOT/etc/shadow" 2>/dev/null)
        own=$(id -gn "$name" 2>/dev/null)
        groups=$(id -nG "$name" 2>/dev/null | tr ' ' '\n' | grep -vx -- "${own:-$name}" | grep -v '^$' | paste -sd, -)
        printf '%s|%s|%s|%s|%s\n' "$name" "$shell" "${gecos%%,*}" "$hash" "$groups" >>"$w/users/users.txt"
        [[ -s $SB_ROOT$home/.ssh/authorized_keys ]] && cp "$SB_ROOT$home/.ssh/authorized_keys" "$w/users/keys/$name"
        any=1
    done < <(getent passwd)
    for f in "$SB_ROOT"/etc/sudoers.d/server-manager-*; do
        [[ -f $f && ${f##*/} != server-manager-deploy ]] && cp -p "$f" "$w/users/sudo/"
    done
    while IFS=: read -r g x gid members; do
        [[ $gid =~ ^[0-9]+$ ]] && (( gid >= 1000 && gid <= 59999 )) || continue
        getent passwd "$g" >/dev/null 2>&1 && continue             # a user's own group
        printf '%s|%s\n' "$g" "$members" >>"$w/users/groups.txt"
    done < <(getent group)
    [[ -n $any ]]
}

_sb_collect_system() {
    local w=$1 p f tz kb
    mkdir -p "$w/system/files"
    tz=$(timedatectl show -p Timezone --value 2>/dev/null)
    { [[ -n $tz ]] && echo "TZ=$tz"
      kb=$(awk -v f="$SB_ROOT/swapfile" '$1 == f {print $3}' "$SB_PROC_SWAPS" 2>/dev/null)
      [[ $kb =~ ^[0-9]+$ ]] && echo "SWAP_MB=$(( (kb + 1023) / 1024 ))"
    } >"$w/system/settings.txt"
    for p in "${SB_SYSTEM_FILES[@]}"; do
        for f in $SB_ROOT$p; do
            [[ -f $f ]] || continue
            mkdir -p "$w/system/files$(dirname "${f#"$SB_ROOT"}")"
            cp -p "$f" "$w/system/files${f#"$SB_ROOT"}"
        done
    done
    if opt_is_applied autoupd 2>/dev/null && [[ -f $SB_ROOT/etc/apt/apt.conf.d/20auto-upgrades ]]; then
        mkdir -p "$w/system/files/etc/apt/apt.conf.d"
        cp -p "$SB_ROOT/etc/apt/apt.conf.d/20auto-upgrades" "$w/system/files/etc/apt/apt.conf.d/"
    fi
    [[ -s $w/system/settings.txt ]] || [[ -n $(find "$w/system/files" -type f -print -quit) ]]
}

_sb_collect_firewall() {
    local w=$1 f
    _ufw_have || return 1
    mkdir -p "$w/firewall"
    for f in user.rules user6.rules ufw.conf; do
        [[ -f $SB_ROOT/etc/ufw/$f ]] && cp -p "$SB_ROOT/etc/ufw/$f" "$w/firewall/"
    done
    [[ -f $SB_ROOT/etc/default/ufw ]] && cp -p "$SB_ROOT/etc/default/ufw" "$w/firewall/default-ufw"
    return 0
}

# db/: a fresh dump of each database + roles, made in the work folder (not left in
# the Database backup folder unencrypted). Sets SB_DB_NOTE when it cannot.
_sb_collect_db() {
    local w=$1 d f dbs
    SB_DB_NOTE=""
    db_installed || return 1
    if [[ $(db_state) != healthy ]]; then SB_DB_NOTE="PostgreSQL not running"; return 1; fi
    dbs=$(db_list_dbs 2>/dev/null) || { SB_DB_NOTE="could not list the databases"; return 1; }
    dbs=$(db_without_test_copies <<<"$dbs")
    # one dump, backup or restore of the Database at a time (the lock db_with_lock uses)
    exec 8>>"$STATE_DIR/db-backup.lock"
    if ! flock -w "${SB_DB_LOCK_WAIT:-600}" 8; then
        exec 8>&-; SB_DB_NOTE="a database backup or restore is running"; return 1
    fi
    mkdir -p "$w/db" "$w/.dbtmp"; chmod 700 "$w/db" "$w/.dbtmp"
    for d in $dbs; do
        if f=$(DB_BACKUP_DIR="$w/.dbtmp" db_backup_one "$d"); then mv -f "$f" "$w/db/$d.dump"
        else SB_DB_NOTE="could not dump $d"; fi
    done
    docker exec "$DB_CT" pg_dumpall -U postgres --globals-only >"$w/db/_roles.sql" 2>/dev/null || rm -f "$w/db/_roles.sql"
    rm -rf "$w/.dbtmp"
    exec 8>&-
    [[ -n $(find "$w/db" -name '*.dump' -print -quit) ]] || { rm -rf "$w/db"; SB_DB_NOTE=${SB_DB_NOTE:-"no database dumped"}; return 1; }
}

# sb_collect <workdir>  - every part that exists + the manifest
sb_collect() {
    local w=$1 parts=() p
    SB_DB_NOTE=""
    for p in tool state users system firewall db; do
        if "_sb_collect_$p" "$w"; then parts+=("$p"); else rm -rf "${w:?}/$p"; fi
    done
    {
        echo "SB_FORMAT=$SB_FORMAT"
        echo "TOOL_VERSION=$VERSION"
        echo "HOST=$(hostname)"
        echo "DATE=$(date '+%F %H:%M')"
        echo "OS_ID=$(. "$SB_ROOT/etc/os-release" 2>/dev/null; echo "${ID:-}")"
        echo "OS_VERSION=$(. "$SB_ROOT/etc/os-release" 2>/dev/null; echo "${VERSION_ID:-}")"
        echo "PARTS=${parts[*]}"
        echo "ALERTS=$(alerts_enabled 2>/dev/null && echo on || echo off)"
    } >"$w/manifest"
}
