# shellcheck shell=bash
# =============================================================================
#  90-update/selfupdate.sh - update this tool from GitHub Releases
#
#  Installs are copied folders (no git). The latest release is read from the
#  GitHub API, its tarball is unpacked next to the install folder and checked,
#  then the folders are swapped with mv. The previous version is kept in
#  <folder>.prev so the update can be undone.
# =============================================================================

SELFUPDATE_DEFAULT_API="https://api.github.com/repos/ChaleeLuna/server-manager/releases/latest"
_su_api() { echo "${SERVER_MANAGER_RELEASE_API:-$SELFUPDATE_DEFAULT_API}"; }   # env override: tests

# version_newer <a> <b>  -> 0 only if a > b   (1.10.0 > 1.9.0)
version_newer() {
    [[ $1 != "$2" && $(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1) == "$1" ]]
}

# _rel_field <json> <key>  -> the raw (still escaped) string value of the first <key>
_rel_field() {
    local re='": *"([^"\\]|\\.)*"'
    grep -oE "\"$2$re" <<<"$1" | head -n1 | sed -E "s/^\"$2\": *\"//; s/\"\$//"
}

# JSON string escapes -> text  (\\ first through a placeholder, so "\\n" stays "\n")
_json_unescape() {
    local s="$1"
    s=${s//\\\\/$'\x01'}
    s=${s//\\r\\n/$'\n'}
    s=${s//\\n/$'\n'}
    s=${s//\\r/}
    s=${s//\\t/$'\t'}
    s=${s//\\\"/\"}
    s=${s//\\\//\/}
    s=${s//$'\x01'/\\}
    printf '%s' "$s"
}

# release_parse  (release JSON on stdin) -> REL_TAG REL_VERSION REL_TARBALL REL_DATE REL_NOTES
release_parse() {
    local json; json=$(cat)
    REL_TAG=$(_rel_field "$json" tag_name)
    [[ -n $REL_TAG ]] || return 1
    REL_VERSION=${REL_TAG#v}
    REL_TARBALL=$(_json_unescape "$(_rel_field "$json" tarball_url)")
    REL_DATE=$(_rel_field "$json" published_at)
    REL_NOTES=$(_json_unescape "$(_rel_field "$json" body)")
    return 0
}

# release_fetch -> 0 with REL_* set, or 1 with REL_ERROR
release_fetch() {
    local json msg
    REL_ERROR=""
    if ! json=$(curl -sS --max-time "${SU_TIMEOUT:-20}" -H 'Accept: application/vnd.github+json' "$(_su_api)" 2>/dev/null) || [[ -z $json ]]; then
        REL_ERROR="Could not reach GitHub (no internet?)."
        return 1
    fi
    if ! grep -q '"tag_name"' <<<"$json"; then
        msg=$(_json_unescape "$(_rel_field "$json" message)")
        if [[ $msg == "Not Found" ]]; then REL_ERROR="No release has been published yet."
        else REL_ERROR="GitHub answered: ${msg:-an unexpected reply}"; fi
        return 1
    fi
    release_parse <<<"$json" || { REL_ERROR="GitHub answered: an unexpected reply"; return 1; }
}

# For the menu label (through `cached`): the latest released version, or nothing
selfupdate_latest_version() { release_fetch && echo "$REL_VERSION"; }

# ---- staging: download, unpack and check a release next to the install folder ----------
su_new_dir()  { printf '%s/.%s-new' "$(dirname "$BASE_DIR")" "$(basename "$BASE_DIR")"; }
su_prev_dir() { printf '%s.prev' "$BASE_DIR"; }

_su_stage_fail() { SU_ERROR=$1; rm -rf "$(su_new_dir)" "$(su_new_dir).tar.gz"; return 1; }

# selfupdate_stage <tarball_url> <version> -> 0 with SU_STAGED, or 1 with SU_ERROR (nothing left behind)
selfupdate_stage() {
    local url="$1" ver="$2" dir tgz f bad="" nv
    SU_STAGED="" SU_ERROR=""
    dir=$(su_new_dir); tgz="$dir.tar.gz"
    rm -rf "$dir" "$tgz"
    mkdir -p "$dir" || { _su_stage_fail "Could not create $dir."; return 1; }
    curl -fsSL --max-time 120 -o "$tgz" "$url" 2>/dev/null \
        || { _su_stage_fail "Could not download the release."; return 1; }
    tar -xzf "$tgz" --strip-components=1 -C "$dir" 2>/dev/null \
        || { _su_stage_fail "Could not unpack the release (damaged download?)."; return 1; }
    rm -f "$tgz"
    for f in server-manager.sh lib/core.sh; do
        [[ -f $dir/$f ]] || { _su_stage_fail "The release is missing $f."; return 1; }
    done
    while IFS= read -r -d '' f; do
        bash -n "$f" 2>/dev/null || bad+="${f#"$dir"/} "
    done < <(find "$dir" -name '*.sh' -print0)
    [[ -z $bad ]] || { _su_stage_fail "The release has syntax errors in: $bad"; return 1; }
    nv=$(sed -n 's/^VERSION="\(.*\)"/\1/p' "$dir/lib/core.sh")
    [[ $nv == "$ver" ]] || { _su_stage_fail "VERSION in the release ($nv) does not match its tag ($ver)."; return 1; }
    chown -R "$(stat -c %u:%g "$BASE_DIR")" "$dir"
    chmod -R go-w "$dir"                    # root runs these files: nobody else may change them
    chmod +x "$dir/server-manager.sh"
    SU_STAGED=$dir
}

# ---- swap and go back --------------------------------------------------------------------
# selfupdate_swap -> SU_STAGED becomes BASE_DIR, the old BASE_DIR becomes .prev (only one kept)
selfupdate_swap() {
    local prev; prev=$(su_prev_dir)
    SU_ERROR=""
    rm -rf "$prev"
    mv "$BASE_DIR" "$prev" || { SU_ERROR="Could not move $BASE_DIR aside."; return 1; }
    if ! mv "$SU_STAGED" "$BASE_DIR"; then
        mv "$prev" "$BASE_DIR"
        rm -rf "$SU_STAGED"
        SU_ERROR="Could not put the new version in place - the old version is back."
        return 1
    fi
}

# selfupdate_prev_version -> VERSION of the kept previous version, or 1 if there is none
selfupdate_prev_version() {
    local f; f="$(su_prev_dir)/lib/core.sh"
    [[ -f $f ]] || return 1
    sed -n 's/^VERSION="\(.*\)"/\1/p' "$f"
}

# selfupdate_rollback -> exchanges BASE_DIR and .prev; on failure every finished move is undone
selfupdate_rollback() {
    local prev tmp; prev=$(su_prev_dir); tmp="$BASE_DIR.swap"
    SU_ERROR=""
    [[ -d $prev ]] || { SU_ERROR="No previous version is kept."; return 1; }
    rm -rf "$tmp"
    mv "$BASE_DIR" "$tmp" || { SU_ERROR="Could not move $BASE_DIR aside."; return 1; }
    if ! mv "$prev" "$BASE_DIR"; then
        mv "$tmp" "$BASE_DIR"; SU_ERROR="Could not restore the previous version - nothing changed."; return 1
    fi
    if ! mv "$tmp" "$prev"; then
        mv "$BASE_DIR" "$prev"; mv "$tmp" "$BASE_DIR"
        SU_ERROR="Could not keep the current version - nothing changed."; return 1
    fi
}

# selfupdate_foreign_entry -> prints the first entry of BASE_DIR that is not part of this tool
# (exit 0), or exit 1 when the folder holds only the tool. The update replaces the whole
# folder, so it must never run on a shared folder such as /root or /usr/local/bin.
selfupdate_foreign_entry() {
    local e
    while IFS= read -r e; do
        case $e in
            server-manager.sh|install.sh|lib|tests|docs|repository-template|repository-template-node|repository-template-multi|.github|README*|LICENSE*|CHANGELOG*|.gitattributes|.gitignore) ;;
            *) printf '%s' "$e"; return 0 ;;
        esac
    done < <(find "$BASE_DIR" -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null)
    return 1
}

# ---- screens -------------------------------------------------------------------------------
# Menu label for "Updates": asks GitHub at most once an hour, quickly
tool_menu_label() {
    local latest; latest=$(SU_TIMEOUT=5 cached release 3600 selfupdate_latest_version)
    if [[ -n $latest ]] && version_newer "$latest" "$VERSION"; then echo "Update $APP - v$latest available"
    else echo "Update $APP - v$VERSION, check for a new version"; fi
}

tool_update() {
    local t="Update $APP"
    if [[ -e $BASE_DIR/.git ]]; then
        ui_msg "$t" "This is a development copy (git) in $BASE_DIR.
Update it with git."; return
    fi
    local other
    if other=$(selfupdate_foreign_entry); then
        ui_msg "$t" "$APP is not in a folder of its own: $BASE_DIR also holds '$other'.
An update replaces the whole folder, so it is not done here.

Move server-manager.sh and lib/ into a folder of their own
(for example /opt/server-manager) and run the tool from there."; return
    fi
    command -v curl >/dev/null || { ui_msg "$t" "curl is needed to download updates. Install it first:  apt install curl  (or: dnf install curl)"; return; }
    ui_info "$t" "Checking GitHub for a new version..."
    release_fetch || { ui_msg "$t" "$REL_ERROR"; return; }
    cache_clear release
    if ! version_newer "$REL_VERSION" "$VERSION"; then
        ui_msg "$t" "v$VERSION is the newest version."; return
    fi
    printf 'Installed : v%s\nNew       : v%s  (released %s)\n\nWHAT IS NEW\n%s\n' \
        "$VERSION" "$REL_VERSION" "${REL_DATE:0:10}" "${REL_NOTES:-(no release notes)}" \
        | ui_text "v$REL_VERSION is available"
    ui_yesno "$t" "Install v$REL_VERSION now (installed: v$VERSION)?
Your settings are kept, the current version is kept as a backup
(Go back to the previous version), and the tool restarts." || return
    ui_info "$t" "Downloading and checking v$REL_VERSION ..."
    selfupdate_stage "$REL_TARBALL" "$REL_VERSION" || { ui_msg "$t" "$SU_ERROR
Nothing was changed."; return; }
    selfupdate_swap || { ui_msg "$t" "$SU_ERROR"; return; }
    log "tool updated v$VERSION -> v$REL_VERSION"
    ui_msg "$t" "Updated to v$REL_VERSION. Restarting...
To undo: Updates > Go back to the previous version."
    selfupdate_restart
}

tool_rollback() {
    local prev t="Go back to the previous version"
    prev=$(selfupdate_prev_version) || { ui_msg "$t" "No previous version is kept."; return; }
    ui_yesno "$t" "Go back from v$VERSION to v$prev?
v$VERSION is kept, so you can update to it again later." || return
    declare -F wb_before_rollback >/dev/null && wb_before_rollback "$(su_prev_dir)"
    selfupdate_rollback || { ui_msg "$t" "$SU_ERROR"; return; }
    cache_clear release
    log "tool rolled back v$VERSION -> v$prev"
    ui_msg "$t" "Back to v$prev. Restarting..."
    selfupdate_restart
}

# Start the newly installed code (exec skips the EXIT trap: clean up by hand)
selfupdate_restart() {
    declare -F clock_stop >/dev/null && clock_stop
    rm -f "$TMP_FILE"
    [[ $UI != plain ]] && clear
    cd "$BASE_DIR" || cd /
    exec bash "$BASE_DIR/server-manager.sh"
}
