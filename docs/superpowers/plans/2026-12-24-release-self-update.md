# Self-update from GitHub Releases Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** "Check for Update > Update server-manager" downloads the latest GitHub Release, checks it, and replaces the install folder, with one-step going back.

**Architecture:** A new file `lib/modules/90-update/selfupdate.sh` owns everything about updating the tool: reading the release from the GitHub API (no jq), staging and checking the tarball next to the install folder, swapping folders with `mv`, going back, and the two UI flows. The old git-based code in `update.sh` is removed. Tests are plain bash scripts run in a Debian Docker container, with the API and tarball served as `file://` URLs.

**Tech Stack:** bash 4+, curl, tar, GNU coreutils; tests: Docker `debian:stable-slim` + curl.

**Spec:** `docs/superpowers/specs/2026-12-24-release-self-update-design.md`

## Global Constraints

- Linux, bash 4+. No new runtime dependencies beyond `curl` and `tar` (no jq, no python).
- API URL: `https://api.github.com/repos/ChaleeLuna/server-manager/releases/latest`. Overridable with the env var `SERVER_MANAGER_RELEASE_API` (used by tests).
- `VERSION="1.0.0"` in `lib/core.sh`. A release's tag is `v$VERSION`; a tag without the leading `v` is also accepted.
- Staging folder: `<parent of BASE_DIR>/.<basename of BASE_DIR>-new`. Previous version: `$BASE_DIR.prev`. Only one previous version is kept.
- Menu label cache: `cached release 3600 ...`. Opening the update item always asks GitHub again.
- Refuse to update when `$BASE_DIR/.git` exists: "This is a development copy (git). Update it with git."
- Never touch anything outside `BASE_DIR`, `BASE_DIR.prev` and the staging folder.
- Log lines via `log`: `tool updated vA -> vB`, `tool rolled back vA -> vB`.
- Screen text in English, same tone as the rest of the tool.
- Tests run only through `tests/run.sh` (Docker). The dev machine is macOS with bash 3.2.
- Commit by path; every commit message ends with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

- **No release published yet** (API answers 404 `{"message": "Not Found"}`): say "No release has been published yet", not "up to date" or a parse error. Test: `test_fetch_not_found` (Task 1).
- **GitHub rate limit** (403 with `"message": "API rate limit exceeded ..."`): show GitHub's message. Test: `test_fetch_rate_limit` (Task 1).
- **Install folder path with a space**: every step works. All tests use `BASE_DIR="$T/opt/server manager"` (Task 1 setup).
- **Staging folder left over from an interrupted update**: it is replaced, not merged. Test: `test_stage_leftover_dir` (Task 2).
- **Release notes with quotes, line breaks and Thai text**: shown as readable text. Test: `test_parse_notes_unescaped` (Task 1).

---

### Task 1: Test harness, version 1.0.0, reading the release

**Files:**
- Create: `tests/Dockerfile`, `tests/run.sh`, `tests/assert.sh`, `tests/selfupdate_test.sh`
- Create: `lib/modules/90-update/selfupdate.sh`
- Modify: `lib/core.sh` (`VERSION="1.0.0"`; comment "versions before 3.0 kept their data" -> "older versions kept their data")

**Interfaces:**
- Produces:
  - `SELFUPDATE_API` = `${SERVER_MANAGER_RELEASE_API:-https://api.github.com/repos/ChaleeLuna/server-manager/releases/latest}`
  - `version_newer <a> <b>` -> exit 0 only if a > b (numbers without `v`, compared with `sort -V`)
  - `release_parse` (GitHub release JSON on stdin) -> sets `REL_TAG REL_VERSION REL_TARBALL REL_DATE REL_NOTES`; exit 1 when there is no `tag_name`
  - `release_fetch` -> exit 0 with `REL_*` set, or exit 1 with `REL_ERROR` set
  - `selfupdate_latest_version` -> prints `REL_VERSION` or nothing (for `cached`)
  - Test helpers (in `tests/selfupdate_test.sh`): `setup_env`, `make_release <version> [core_version] [extra_setup_fn]` -> prints the tarball path, `make_api <tag> <tarball_path> <notes_json_escaped>` -> writes `$T/api.json` and exports `SERVER_MANAGER_RELEASE_API=file://$T/api.json`

- [ ] **Step 1: Commit the pending alerts-config fix (already done and verified in the working tree)**

```bash
git add -- lib/core.sh lib/modules/12-alerts/telegram.sh
git commit -m "fix: alerts settings were saved to /alerts.conf

CONF_DIR was set in telegram.sh, which loads after alerts.sh. Move it to
core.sh and move an existing /alerts.conf to /etc/server-manager.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>" -- lib/core.sh lib/modules/12-alerts/telegram.sh
```

- [ ] **Step 2: Build the harness**

- `tests/Dockerfile`: `FROM debian:stable-slim`, install `curl ca-certificates`.
- `tests/run.sh [test_name]`: build image `server-manager-test` from `tests/`, then `docker run --rm -v "<repo>:/src:ro" server-manager-test bash /src/tests/selfupdate_test.sh [test_name]`. Exit code = the test script's.
- `tests/assert.sh`: `assert_eq <expected> <actual> <label>`, `assert_true <label> <cmd...>`, `assert_false <label> <cmd...>`, `assert_contains <haystack> <needle> <label>`. Each prints `ok`/`FAIL label: details` and counts failures in `FAILS`.
- `tests/selfupdate_test.sh`: runs every `test_*` function (or only the one given) in its own subshell after `setup_env`; prints a summary; exits 1 if any failed.
- `setup_env`: `T=$(mktemp -d)`; copy `/src` without `.git` into `BASE_DIR="$T/opt/server manager"`; `source "$BASE_DIR/lib/core.sh"`; then `STATE_DIR=$T/state LOG_FILE=$T/sm.log`; `mkdir -p "$STATE_DIR"`; source `lib/shared/system.sh` and `lib/modules/90-update/selfupdate.sh` from `BASE_DIR`; stub UI: `ui_msg` and `ui_text` append their text to `$T/ui.log`, `ui_info` does nothing, `ui_yesno` returns `${ANSWER:-1}`, `selfupdate_restart` appends `restarted` to `$T/ui.log`.
- `make_release`: copies `BASE_DIR` to `$T/build/ChaleeLuna-server-manager-abc1234/`, sets its `VERSION` to `core_version` (default = version), runs `extra_setup_fn <dir>` if given, `tar -czf "$T/rel/<version>.tar.gz"` with that one top folder.

- [ ] **Step 3: Write the failing tests**

```bash
test_version_is_1_0_0() { assert_eq "1.0.0" "$VERSION" "VERSION"; }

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
```

- [ ] **Step 4: Run, expect failures**

Run: `tests/run.sh`
Expected: FAIL for every test above (`VERSION` is 3.0, functions not defined).

- [ ] **Step 5: Implement in `selfupdate.sh` and set `VERSION="1.0.0"`**

`release_fetch`: `curl -sS --max-time 20 -H 'Accept: application/vnd.github+json'` (no `-f`: GitHub's error bodies carry the message). curl fails -> `REL_ERROR="Could not reach GitHub (no internet?)"`. `"message": "Not Found"` -> `"No release has been published yet."`. Any other `"message"` -> that text. Otherwise `release_parse`.

`release_parse`: read the JSON from stdin; get each string field with `grep -oE '"<key>": *"([^"\\]|\\.)*"'` and strip the key. Unescape `body` in this order: `\r\n`->newline, `\n`->newline, `\"`->`"`, `\\`->`\`. (Thai text arrives as raw UTF-8 from GitHub, so `\uXXXX` handling is not needed.) `REL_VERSION` = `REL_TAG` without a leading `v`.

- [ ] **Step 6: Run, expect pass**

Run: `tests/run.sh`
Expected: all tests `ok`, exit 0.

- [ ] **Step 7: Commit**

```bash
git add -- tests lib/modules/90-update/selfupdate.sh lib/core.sh
git commit -m "feat: read the latest GitHub release; version 1.0.0

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>" -- tests lib/modules/90-update/selfupdate.sh lib/core.sh
```

---

### Task 2: Download and check a release (staging)

**Files:**
- Modify: `lib/modules/90-update/selfupdate.sh`, `tests/selfupdate_test.sh`

**Interfaces:**
- Consumes: Task 1 helpers `make_release`, `make_api`.
- Produces:
  - `su_new_dir` -> prints `<parent of BASE_DIR>/.<basename BASE_DIR>-new`
  - `su_prev_dir` -> prints `$BASE_DIR.prev`
  - `selfupdate_stage <tarball_url> <version>` -> exit 0 with `SU_STAGED` = staging folder, ready to swap; exit 1 with `SU_ERROR` set and no staging folder left. Called directly, never in `$(...)`.

- [ ] **Step 1: Write the failing tests**

```bash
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
```

- [ ] **Step 2: Run, expect failures**

Run: `tests/run.sh`
Expected: the new `test_stage_*` FAIL (functions not defined); Task 1 tests still pass.

- [ ] **Step 3: Implement `su_new_dir`, `su_prev_dir`, `selfupdate_stage` in `selfupdate.sh`**

Order: remove any old staging folder; `curl -fsSL --max-time 120` to a temp file (failure -> `SU_ERROR` containing "download"); `tar -xzf --strip-components=1 -C <staging>` (failure -> "could not unpack"); require `server-manager.sh` and `lib/core.sh`; `bash -n` every `*.sh` (error names the file); `VERSION` read from the new `lib/core.sh` must equal `<version>` (error says "VERSION ... does not match"); `chown -R` to `stat -c %u:%g "$BASE_DIR"`; `chmod +x server-manager.sh`. Every failure removes the staging folder.

- [ ] **Step 4: Run, expect pass**

Run: `tests/run.sh`
Expected: all `ok`.

- [ ] **Step 5: Commit**

```bash
git add -- lib/modules/90-update/selfupdate.sh tests/selfupdate_test.sh
git commit -m "feat: download and check a release before installing it

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>" -- lib/modules/90-update/selfupdate.sh tests/selfupdate_test.sh
```

---

### Task 3: Swap folders and go back

**Files:**
- Modify: `lib/modules/90-update/selfupdate.sh`, `tests/selfupdate_test.sh`

**Interfaces:**
- Consumes: `selfupdate_stage`, `SU_STAGED`, `su_prev_dir` (Task 2).
- Produces:
  - `selfupdate_swap` -> uses `SU_STAGED`; exit 0 = new code in `BASE_DIR`, old code in `.prev`; exit 1 with `SU_ERROR`, `BASE_DIR` holds the old code again
  - `selfupdate_prev_version` -> prints the `VERSION` in `.prev`; exit 1 if there is no `.prev`
  - `selfupdate_rollback` -> exchanges `BASE_DIR` and `.prev`; exit 1 with `SU_ERROR` if there is no `.prev` or a move fails (then nothing changed)

- [ ] **Step 1: Write the failing tests**

```bash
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
    assert_eq "1.0.0" "$(_ver "$BASE_DIR")" "unchanged"
}
```

- [ ] **Step 2: Run, expect failures**

Run: `tests/run.sh`
Expected: new tests FAIL, earlier tests pass.

- [ ] **Step 3: Implement `selfupdate_swap`, `selfupdate_prev_version`, `selfupdate_rollback`**

Use plain `mv` (tests override it). Swap: `rm -rf .prev`; `mv BASE_DIR .prev`; `mv SU_STAGED BASE_DIR`, and on failure `mv .prev BASE_DIR`. Rollback goes through a temporary name next to `BASE_DIR` (`BASE_DIR.swap`) and undoes each completed move if a later one fails.

- [ ] **Step 4: Run, expect pass**

Run: `tests/run.sh`
Expected: all `ok`.

- [ ] **Step 5: Commit**

```bash
git add -- lib/modules/90-update/selfupdate.sh tests/selfupdate_test.sh
git commit -m "feat: install a staged release and go back to the previous one

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>" -- lib/modules/90-update/selfupdate.sh tests/selfupdate_test.sh
```

---

### Task 4: Menu, screens, removing the git updater

**Files:**
- Modify: `lib/modules/90-update/selfupdate.sh`, `lib/modules/90-update/update.sh` (delete `_tool_git` and the old `tool_update`, i.e. the whole `# ---- this tool` section), `lib/modules/90-update/module.sh`, `tests/selfupdate_test.sh`

**Interfaces:**
- Consumes: `release_fetch`, `version_newer`, `selfupdate_stage`, `selfupdate_swap`, `selfupdate_prev_version`, `selfupdate_rollback`, `selfupdate_latest_version`.
- Produces:
  - `tool_update` -> the update screen flow
  - `tool_rollback` -> the go-back screen flow
  - `tool_menu_label` -> prints `Update $APP (v$VERSION)` or `Update $APP - v<new> available`
  - `selfupdate_restart` -> `declare -F clock_stop >/dev/null && clock_stop`, then `exec bash "$BASE_DIR/server-manager.sh"`

- [ ] **Step 1: Write the failing tests**

```bash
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
    assert_eq "Update server-manager (v1.0.0)" "$(tool_menu_label)" "same"
}

test_rollback_flow() {
    _api_for 1.1.0; ANSWER=0 tool_update
    VERSION=1.1.0 ANSWER=0 tool_rollback
    assert_eq "1.0.0" "$(_ver "$BASE_DIR")" "back"
    assert_contains "$(cat "$LOG_FILE")" "tool rolled back v1.1.0 -> v1.0.0" "logged"
}
```

- [ ] **Step 2: Run, expect failures**

Run: `tests/run.sh`
Expected: new tests FAIL, earlier tests pass.

- [ ] **Step 3: Implement `tool_update`, `tool_rollback`, `tool_menu_label`, `selfupdate_restart`**

`tool_update`, in this order: `.git` guard; require `curl`; `ui_info` "Checking GitHub ..."; `release_fetch` (error -> `ui_msg` with `REL_ERROR`); `cache_clear release`; not newer -> "v$VERSION is the newest version."; otherwise `ui_yesno` showing installed version, new version, `REL_DATE` (date part) and the first 30 lines of `REL_NOTES`; stage (failure -> `ui_msg` with `SU_ERROR`, "Nothing was changed."); swap (failure -> `ui_msg` with `SU_ERROR`); `log "tool updated v$VERSION -> v$REL_VERSION"`; `ui_msg` "Updated to v<new>. Restarting..."; `selfupdate_restart`.
`tool_rollback`: no `.prev` -> message; `ui_yesno` "Go back from v$VERSION to v<prev>?"; `selfupdate_rollback`; log; restart.
`tool_menu_label`: `cached release 3600 selfupdate_latest_version`; newer -> the "available" form.

- [ ] **Step 4: Wire the menu and help in `module.sh`; delete the git updater from `update.sh`**

Menu item `tool` uses `"$(tool_menu_label)"`. Add item `rollback "Go back to the previous version (v<prev>)"` only when `selfupdate_prev_version` succeeds; case `rollback) tool_rollback ;;`. In `update_help`, replace the `UPDATE THIS TOOL` paragraph with: it updates from GitHub Releases of ChaleeLuna/server-manager; release notes are shown first; settings in /etc/server-manager and /var/lib/server-manager are kept; the previous version is kept next to the tool's folder (`<folder>.prev`) and "Go back to the previous version" restores it.

- [ ] **Step 5: Run the tests and a syntax check of the whole tool**

Run: `tests/run.sh && docker run --rm -v "$PWD:/src:ro" server-manager-test bash -c 'for f in /src/server-manager.sh /src/lib/*.sh /src/lib/*/*.sh /src/lib/modules/*/*.sh; do bash -n "$f" || exit 1; done; echo syntax-ok'`
Expected: all tests `ok`, then `syntax-ok`. Also `grep -rn '_tool_git\|merge --ff-only' lib` prints nothing.

- [ ] **Step 6: Commit**

```bash
git add -- lib/modules/90-update tests/selfupdate_test.sh
git commit -m "feat: update server-manager from GitHub Releases, with go back

Replaces the git-based updater: installs are copied folders.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>" -- lib/modules/90-update tests/selfupdate_test.sh
```

---

### Task 5: Publish v1.0.0 and test against real GitHub

**Files:**
- Create: `tests/e2e_github.sh` (not part of `run.sh`; runs on demand)

- [ ] **Step 1: Ask the user before anything leaves the machine**

Ask, in one line each: push `main` to `origin`? create release `v1.0.0` from `main` with these notes? Wait for yes.

- [ ] **Step 2: Push and create the release**

Run: `git push origin main && gh release create v1.0.0 --target main --title v1.0.0 --notes "<notes the user approved>"`
Expected: `gh release view v1.0.0` shows the release.

- [ ] **Step 3: Write `tests/e2e_github.sh`**

Same `setup_env` (source it from `selfupdate_test.sh` or move `setup_env` into `tests/assert.sh` if sharing needs it), without `SERVER_MANAGER_RELEASE_API`; set the copied install's `VERSION` to `0.9.0` (and `VERSION=0.9.0` in the shell); `ANSWER=0 tool_update`; assert the installed `VERSION` is `1.0.0` and `.prev` holds `0.9.0`.

- [ ] **Step 4: Run it**

Run: `docker run --rm -v "$PWD:/src:ro" server-manager-test bash /src/tests/e2e_github.sh`
Expected: all `ok`.

- [ ] **Step 5: Commit and push**

```bash
git add -- tests/e2e_github.sh
git commit -m "test: end-to-end update against GitHub

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>" -- tests/e2e_github.sh
git push origin main
```
