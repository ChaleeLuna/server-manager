# shellcheck shell=bash
# =============================================================================
#  48-backup/config.sh - paths, settings (backup.conf) and the backup key
#  System paths are read and written as "$SB_ROOT/<path>" (SB_ROOT is empty on a
#  real server; tests point it at a temp folder).
# =============================================================================

SB_ROOT=${SB_ROOT:-}
SB_DIR=${SB_DIR:-/var/backups/server-manager/server}     # encrypted backups on this server
SB_SAVE_DIR=${SB_SAVE_DIR:-/var/backups/server-manager}   # before-restore-<stamp>.tar.gz
SB_CONF="$CONF_DIR/backup.conf"
SB_KEY="$CONF_DIR/backup.key"                             # 32 characters, 600, never in a backup
SB_UNIT=server-manager-server-backup
SB_UNIT_DIR=${SB_UNIT_DIR:-/etc/systemd/system}
SB_CRON=${SB_CRON:-/etc/cron.d/server-manager-server-backup}
SB_PROC_SWAPS=${SB_PROC_SWAPS:-/proc/swaps}
SB_FORMAT=1
SB_ALPHABET=ABCDEFGHJKLMNPQRSTUVWXYZ23456789               # no 0/O, 1/I/L

SB_KEYS=(SB_SCHEDULE SB_KEEP_LOCAL SB_KEEP_DRIVE)

sb_defaults() { SB_SCHEDULE=off SB_KEEP_LOCAL=3 SB_KEEP_DRIVE=14; }

sb_load() {
    sb_defaults
    [[ -f $SB_CONF ]] || return 0
    local k v
    while IFS='=' read -r k v; do
        case $k in
            SB_SCHEDULE) [[ $v == off || $v =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] && SB_SCHEDULE=$v ;;
            SB_KEEP_LOCAL|SB_KEEP_DRIVE)
                         [[ $v =~ ^[0-9]{1,2}$ ]] && (( v >= 1 )) && printf -v "$k" '%s' "$v" ;;
        esac
    done <"$SB_CONF"
}

sb_save() {
    local k
    mkdir -p "$CONF_DIR"
    ( umask 077
      { echo "# server-manager Server backup settings"; for k in "${SB_KEYS[@]}"; do echo "$k=${!k}"; done; } >"$SB_CONF" )
    chmod 600 "$SB_CONF"
}

# sb_key_norm <text>  - upper case, no spaces or dashes
sb_key_norm() { local k=${1^^}; k=${k//[[:space:]]/}; printf '%s' "${k//-/}"; }

sb_key_have() { [[ -s $SB_KEY ]] && grep -Eqx "[$SB_ALPHABET]{32}" "$SB_KEY"; }

# sb_key_new  - makes and stores a new key, prints it
sb_key_new() {
    local k
    k=$(LC_ALL=C tr -dc "$SB_ALPHABET" </dev/urandom | head -c 32)
    mkdir -p "$CONF_DIR"
    ( umask 077; printf '%s\n' "$k" >"$SB_KEY" )
    chmod 600 "$SB_KEY"
    printf '%s\n' "$k"
}

# sb_key_show  - the key in groups of 4
sb_key_show() { sed -E 's/(....)/\1-/g; s/-$//' "$SB_KEY"; }

# apt waits for the lock (unattended-upgrades holds it right after a cloud server boots)
sb_apt_install() { DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y "$@" >/dev/null 2>&1; }

_sb_have_gpg() { command -v gpg >/dev/null 2>&1; }
# sb_need_gpg  - gpg installed (gnupg) or 1
sb_need_gpg() { _sb_have_gpg && return 0; sb_apt_install gnupg; _sb_have_gpg; }
