# shellcheck shell=bash
# =============================================================================
#  48-backup/open.sh - decrypt and unpack a server backup, check its manifest,
#  fetch one from Google Drive
# =============================================================================

# sb_open <file> <key> <dir>  - 0 when <dir> holds a backup this version can restore;
# else 1 + SB_REASON, and <dir> is emptied
sb_open() {
    local f=$1 key d=$3 v rc
    key=$(sb_key_norm "$2"); SB_REASON=""
    sb_need_gpg || { SB_REASON="gpg could not be installed (apt-get install gnupg)"; return 1; }
    gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 3 -d "$f" 3<<<"$key" 2>/dev/null |
        tar -xzf - -C "$d" 2>/dev/null
    rc=("${PIPESTATUS[@]}")
    if (( rc[0] || rc[1] )); then SB_REASON="wrong key or damaged file"
    elif [[ ! -f $d/manifest || $(sb_manifest "$d" SB_FORMAT) != "$SB_FORMAT" ]]; then SB_REASON="not a server backup"
    else
        v=$(sb_manifest "$d" TOOL_VERSION)
        if [[ $v != "$VERSION" && $(printf '%s\n%s\n' "$VERSION" "$v" | sort -V | tail -n1) == "$v" ]]; then
            SB_REASON="made by a newer version ($v) - run Updates first"
        fi
    fi
    [[ -z $SB_REASON ]] && return 0
    find "$d" -mindepth 1 -delete 2>/dev/null
    return 1
}

# sb_os_differs <dir>  - 0 when the backup's OS id or version is not this server's
sb_os_differs() {
    local id ver
    id=$(. "$SB_ROOT/etc/os-release" 2>/dev/null; echo "${ID:-}")
    ver=$(. "$SB_ROOT/etc/os-release" 2>/dev/null; echo "${VERSION_ID:-}")
    [[ $(sb_manifest "$1" OS_ID) != "$id" || $(sb_manifest "$1" OS_VERSION) != "$ver" ]]
}

# sb_drive_get <host> <file> <dest>
sb_drive_get() { db_rclone copyto "gdrive:$(sb_drive_dir "$1")/$2" "$3" >/dev/null 2>&1 && [[ -s $3 ]]; }
