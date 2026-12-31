#!/usr/bin/env bash
# Tests for lib/modules/90-update/selfupdate.sh - run with tests/run.sh (Docker)
# shellcheck disable=SC2030,SC2031
source /src/tests/assert.sh

# A copy of the tool in a folder whose path has a space; UI calls are recorded in $T/ui.log
setup_env() {
    T=$(mktemp -d)
    BASE_DIR="$T/opt/server manager"
    mkdir -p "$BASE_DIR"
    tar -C /src --exclude=./.git --exclude=./.superpowers -cf - . | tar -C "$BASE_DIR" -xf -
    # the tests are written for an installed v1.0.0, whatever the real version is
    sed -i 's/^VERSION=.*/VERSION="1.0.0"/' "$BASE_DIR/lib/core.sh"
    # shellcheck disable=SC1091
    source "$BASE_DIR/lib/core.sh"
    STATE_DIR=$T/state LOG_FILE=$T/sm.log
    mkdir -p "$STATE_DIR"
    # shellcheck disable=SC1091
    source "$BASE_DIR/lib/shared/system.sh"
    # shellcheck disable=SC1091
    source "$BASE_DIR/lib/modules/90-update/selfupdate.sh"
    ui_msg()  { printf '%s\n%s\n' "$1" "$2" >>"$T/ui.log"; }
    ui_text() { cat >>"$T/ui.log"; }
    ui_info() { :; }
    ui_yesno() { printf '%s\n%s\n' "$1" "$2" | tee -a "$T/yesno.log" >>"$T/ui.log"; return "${ANSWER:-1}"; }
    selfupdate_restart() { echo restarted >>"$T/ui.log"; }
    touch "$T/ui.log"
}

# make_release <version> [core_version] [extra_setup_fn]  -> prints the tarball path
make_release() {
    local v="$1" cv="${2:-$1}" fn="${3:-}" top="ChaleeLuna-server-manager-abc1234"
    local b="$T/build/$v-$RANDOM"
    mkdir -p "$b/$top" "$T/rel"
    cp -a "$BASE_DIR/." "$b/$top/"
    sed -i "s/^VERSION=.*/VERSION=\"$cv\"/" "$b/$top/lib/core.sh"
    [[ -n $fn ]] && "$fn" "$b/$top"
    tar -C "$b" -czf "$T/rel/$v.tar.gz" "$top"
    echo "$T/rel/$v.tar.gz"
}

# make_api <tag> <tarball_path> <notes, JSON-escaped>
make_api() {
    printf '{\n  "tag_name": "%s",\n  "published_at": "2026-12-30T08:00:00Z",\n  "tarball_url": "file://%s",\n  "body": "%s"\n}\n' \
        "$1" "$2" "$3" >"$T/api.json"
    export SERVER_MANAGER_RELEASE_API="file://$T/api.json"
}

# ---- Task 1: version, reading the release ------------------------------------------
# the real VERSION must be X.Y.Z: release tags are v$VERSION and the updater compares them
test_version_is_semver() {
    assert_true "VERSION is X.Y.Z" grep -qE '^VERSION="[0-9]+\.[0-9]+\.[0-9]+"$' /src/lib/core.sh
}

test_version_newer() {
    assert_true  "1.10.0 > 1.9.0" version_newer 1.10.0 1.9.0
    assert_true  "1.0.1 > 1.0.0"  version_newer 1.0.1 1.0.0
    assert_false "1.0.0 = 1.0.0"  version_newer 1.0.0 1.0.0
    assert_false "0.9.0 < 1.0.0"  version_newer 0.9.0 1.0.0
}

test_parse_release() {
    release_parse <<'EOF'
{
  "tag_name": "v1.1.0",
  "published_at": "2026-12-30T08:00:00Z",
  "tarball_url": "https://api.github.com/repos/ChaleeLuna/server-manager/tarball/v1.1.0",
  "body": "First line"
}
EOF
    assert_eq "v1.1.0" "$REL_TAG" "tag"
    assert_eq "1.1.0" "$REL_VERSION" "version"
    assert_eq "https://api.github.com/repos/ChaleeLuna/server-manager/tarball/v1.1.0" "$REL_TARBALL" "tarball"
    assert_eq "2026-12-30" "${REL_DATE:0:10}" "date"
}

test_parse_tag_without_v() {
    release_parse <<<'{"tag_name": "1.2.0", "tarball_url": "x", "body": ""}'
    assert_eq "1.2.0" "$REL_VERSION" "version"
}

test_parse_notes_unescaped() {
    release_parse <<<'{"tag_name": "v1.1.0", "tarball_url": "x", "body": "Fix \"ssh\" port\r\nแก้บั๊ก\nC:\\path"}'
    assert_eq 'Fix "ssh" port' "$(sed -n 1p <<<"$REL_NOTES")" "quotes + CRLF"
    assert_eq 'แก้บั๊ก' "$(sed -n 2p <<<"$REL_NOTES")" "thai"
    assert_eq 'C:\path' "$(sed -n 3p <<<"$REL_NOTES")" "backslash"
}

test_fetch_ok() {
    make_api v1.1.0 /tmp/x.tar.gz "notes"
    assert_true "fetch" release_fetch
    assert_eq "1.1.0" "$REL_VERSION" "version"
}

test_fetch_not_found() {
    printf '{"message": "Not Found", "documentation_url": "x"}' >"$T/api.json"
    export SERVER_MANAGER_RELEASE_API="file://$T/api.json"
    assert_false "fetch" release_fetch
    assert_contains "$REL_ERROR" "No release has been published yet" "error"
}

test_fetch_rate_limit() {
    printf '{"message": "API rate limit exceeded for 203.0.113.9."}' >"$T/api.json"
    export SERVER_MANAGER_RELEASE_API="file://$T/api.json"
    assert_false "fetch" release_fetch
    assert_contains "$REL_ERROR" "API rate limit exceeded" "error"
}

test_fetch_offline() {
    export SERVER_MANAGER_RELEASE_API="file:///nonexistent/api.json"
    assert_false "fetch" release_fetch
    assert_contains "$REL_ERROR" "Could not reach GitHub" "error"
}

# ---- Task 2: download and check (staging) ---------------------------------------------
test_stage_ok() {
    local tb; tb=$(make_release 1.1.0)
    assert_true "stage" selfupdate_stage "file://$tb" 1.1.0
    assert_eq "$(su_new_dir)" "$SU_STAGED" "staged path"
    assert_true "has main script" test -x "$SU_STAGED/server-manager.sh"
    assert_contains "$(cat "$SU_STAGED/lib/core.sh")" 'VERSION="1.1.0"' "new version"
    assert_contains "$(cat "$BASE_DIR/lib/core.sh")" 'VERSION="1.0.0"' "install untouched"
}

test_stage_owner() {
    chown -R 1234:1234 "$BASE_DIR"
    local tb; tb=$(make_release 1.1.0)
    selfupdate_stage "file://$tb" 1.1.0
    assert_eq "1234:1234" "$(stat -c %u:%g "$SU_STAGED/lib/core.sh")" "owner"
}

test_stage_version_mismatch() {
    local tb; tb=$(make_release 1.1.0 1.0.0)
    assert_false "stage" selfupdate_stage "file://$tb" 1.1.0
    assert_contains "$SU_ERROR" "VERSION" "error"
    assert_false "staging removed" test -e "$(su_new_dir)"
}

_add_broken() { echo 'if then fi' >"$1/lib/broken.sh"; }
test_stage_syntax_error() {
    local tb; tb=$(make_release 1.1.0 1.1.0 _add_broken)
    assert_false "stage" selfupdate_stage "file://$tb" 1.1.0
    assert_contains "$SU_ERROR" "broken.sh" "error"
}

_drop_main() { rm "$1/server-manager.sh"; }
test_stage_missing_file() {
    local tb; tb=$(make_release 1.1.0 1.1.0 _drop_main)
    assert_false "stage" selfupdate_stage "file://$tb" 1.1.0
    assert_contains "$SU_ERROR" "server-manager.sh" "error"
}

test_stage_corrupt_tarball() {
    echo "not a tarball" >"$T/bad.tar.gz"
    assert_false "stage" selfupdate_stage "file://$T/bad.tar.gz" 1.1.0
    assert_contains "$SU_ERROR" "unpack" "error"
    assert_false "staging removed" test -e "$(su_new_dir)"
}

test_stage_download_fails() {
    assert_false "stage" selfupdate_stage "file:///nonexistent.tar.gz" 1.1.0
    assert_contains "$SU_ERROR" "download" "error"
}

test_stage_leftover_dir() {
    mkdir -p "$(su_new_dir)"; touch "$(su_new_dir)/junk"
    local tb; tb=$(make_release 1.1.0)
    assert_true "stage" selfupdate_stage "file://$tb" 1.1.0
    assert_false "junk gone" test -e "$SU_STAGED/junk"
}

# ---- Task 3: swap folders, go back -------------------------------------------------------
_ver() { sed -n 's/^VERSION="\(.*\)"/\1/p' "$1/lib/core.sh"; }
_stage() { local tb; tb=$(make_release "$1"); selfupdate_stage "file://$tb" "$1"; }

test_swap_ok() {
    _stage 1.1.0
    assert_true "swap" selfupdate_swap
    assert_eq "1.1.0" "$(_ver "$BASE_DIR")" "new installed"
    assert_eq "1.0.0" "$(_ver "$(su_prev_dir)")" "old kept"
    assert_false "staging gone" test -e "$(su_new_dir)"
    assert_eq "1.0.0" "$(selfupdate_prev_version)" "prev version"
}

test_swap_replaces_old_prev() {
    cp -a "$BASE_DIR" "$(su_prev_dir)"; sed -i 's/^VERSION=.*/VERSION="0.9.0"/' "$(su_prev_dir)/lib/core.sh"
    _stage 1.1.0; selfupdate_swap
    assert_eq "1.0.0" "$(_ver "$(su_prev_dir)")" "only one previous"
}

test_swap_second_move_fails() {
    _stage 1.1.0
    mv() { [[ $1 == "$SU_STAGED" ]] && return 1; command mv "$@"; }
    assert_false "swap" selfupdate_swap
    unset -f mv
    assert_eq "1.0.0" "$(_ver "$BASE_DIR")" "old code back in place"
    assert_true "error set" test -n "$SU_ERROR"
}

test_rollback() {
    _stage 1.1.0; selfupdate_swap
    assert_true "rollback" selfupdate_rollback
    assert_eq "1.0.0" "$(_ver "$BASE_DIR")" "back to old"
    assert_eq "1.1.0" "$(_ver "$(su_prev_dir)")" "new kept as prev"
}

test_rollback_without_prev() {
    assert_false "prev version" selfupdate_prev_version
    assert_false "rollback" selfupdate_rollback
    assert_contains "$SU_ERROR" "No previous version" "error"
    assert_eq "1.0.0" "$(_ver "$BASE_DIR")" "unchanged"
}

# ---- Task 4: screens and menu -------------------------------------------------------------
_api_for() { local tb; tb=$(make_release "$1"); make_api "v$1" "$tb" "Release notes for $1"; }

test_update_refuses_git_copy() {
    mkdir "$BASE_DIR/.git"; _api_for 1.1.0
    tool_update
    assert_contains "$(cat "$T/ui.log")" "development copy" "message"
    assert_eq "1.0.0" "$(_ver "$BASE_DIR")" "unchanged"
}

test_update_up_to_date() {
    _api_for 1.0.0
    tool_update
    assert_contains "$(cat "$T/ui.log")" "v1.0.0 is the newest version" "message"
}

test_update_no_release() {
    printf '{"message": "Not Found"}' >"$T/api.json"; export SERVER_MANAGER_RELEASE_API="file://$T/api.json"
    tool_update
    assert_contains "$(cat "$T/ui.log")" "No release has been published yet" "message"
}

test_update_declined() {
    _api_for 1.1.0; ANSWER=1 tool_update
    assert_contains "$(cat "$T/ui.log")" "Release notes for 1.1.0" "asked"
    assert_eq "1.0.0" "$(_ver "$BASE_DIR")" "unchanged"
    assert_false "no staging" test -e "$(su_new_dir)"
}

test_update_accepted() {
    _api_for 1.1.0; ANSWER=0 tool_update
    assert_eq "1.1.0" "$(_ver "$BASE_DIR")" "installed"
    assert_contains "$(cat "$T/ui.log")" "Release notes for 1.1.0" "notes shown"
    assert_contains "$(cat "$T/ui.log")" "restarted" "restarted"
    assert_contains "$(cat "$LOG_FILE")" "tool updated v1.0.0 -> v1.1.0" "logged"
}

test_update_bad_release_keeps_install() {
    local tb; tb=$(make_release 1.1.0 1.0.0); make_api v1.1.0 "$tb" "x"
    ANSWER=0 tool_update
    assert_eq "1.0.0" "$(_ver "$BASE_DIR")" "unchanged"
    assert_contains "$(cat "$T/ui.log")" "VERSION" "reason shown"
    assert_false "not restarted" grep -q restarted "$T/ui.log"
}

test_menu_label() {
    _api_for 1.1.0
    assert_eq "Update server-manager - v1.1.0 available" "$(tool_menu_label)" "newer"
    cache_clear release; _api_for 1.0.0
    assert_eq "Update server-manager - v1.0.0, check for a new version" "$(tool_menu_label)" "same"
}

test_rollback_flow() {
    _api_for 1.1.0; ANSWER=0 tool_update
    VERSION=1.1.0 ANSWER=0 tool_rollback
    assert_eq "1.0.0" "$(_ver "$BASE_DIR")" "back"
    assert_contains "$(cat "$LOG_FILE")" "tool rolled back v1.1.0 -> v1.0.0" "logged"
}

# ---- final review fixes ------------------------------------------------------------------
test_update_refuses_shared_folder() {
    touch "$BASE_DIR/.bashrc"; _api_for 1.1.0
    ANSWER=0 tool_update
    assert_contains "$(cat "$T/ui.log")" "not in a folder of its own" "message"
    assert_eq "1.0.0" "$(_ver "$BASE_DIR")" "unchanged"
    assert_true "other file still there" test -f "$BASE_DIR/.bashrc"
}

_group_writable() { chmod -R g+w,o+w "$1"; }
test_stage_not_writable_by_others() {
    local tb; tb=$(make_release 1.1.0 1.1.0 _group_writable)
    selfupdate_stage "file://$tb" 1.1.0
    assert_eq "0" "$(find "$SU_STAGED" -perm /022 | wc -l)" "group/other-writable entries"
}

test_update_question_is_short() {
    local tb notes="" i; tb=$(make_release 1.1.0)
    for i in $(seq 1 40); do notes+="Change number $i\\n"; done
    make_api v1.1.0 "$tb" "$notes"
    ANSWER=1 tool_update
    assert_contains "$(cat "$T/ui.log")" "Change number 40" "all notes shown"
    assert_false "notes not in the question" grep -q "Change number" "$T/yesno.log"
    assert_true "question at most 8 lines" test "$(wc -l <"$T/yesno.log")" -le 8
}

# run only when executed (tests/e2e_github.sh sources this file for its helpers)
test_foreign_entry_knows_the_template_folder() {
    BASE_DIR=$T/tool; mkdir -p "$BASE_DIR"/{lib,docs,repository-template,repository-template-node,repository-template-multi,.github}; touch "$BASE_DIR/server-manager.sh"
    assert_eq "" "$(selfupdate_foreign_entry)" "only the tool"
    mkdir "$BASE_DIR/other"
    assert_eq other "$(selfupdate_foreign_entry)" "still finds others"
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
