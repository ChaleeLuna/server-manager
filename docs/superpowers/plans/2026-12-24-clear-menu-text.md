# Clear Menu Text Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every fixed-option menu hides the code column and shows one clear line per item ("<Item name> - <what it does>"), fitting 80x24.

**Architecture:** `ui_menu` / `ui_checklist` in `lib/ui.sh` learn a call-prefix switch `UI_NOTAGS=1` (whiptail `--notags`, dialog `--no-tags`, plain mode prints no tag). Each module's fixed menus get the prefix and rewritten descriptions; internal tags and `case` branches do not change. A static test parses the sources to prove which menus hide tags and that every description fits 62 characters.

**Tech Stack:** bash 4+, whiptail/dialog; tests in Docker (`debian:stable-slim` + curl + whiptail + tmux).

**Spec:** `docs/superpowers/specs/2026-12-24-clear-menu-text-design.md`

## Global Constraints

- English UI. Do not change what any item does; do not rename any tag or `case` branch.
- Hide tags only with the call prefix `UI_NOTAGS=1` (same line as `ui_menu "` / `ui_checklist "`).
- Description form `<Item name> - <what it does>`; max **62 characters** including live values (each `$(...)`, `${...}`, `$var` counts as 8).
- Say the effect where true: "(only shows)", "(asks first)", "restarts X", "cannot be undone". Keep live state (ON/OFF, counts, versions).
- Header text at most 3 lines; may end with "Start with: <item>".
- Data pickers and the main menu keep their tags. Mixed menus keep tags; only their action row text becomes explicit.
- Every `Menu > Item` breadcrumb in help screens and messages must name an item exactly as now shown.
- Tests run only via `tests/run.sh` (Docker). Commits by path, ending with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Ends at commits on main; no VERSION bump, no release.

## Review Focus

- **Menus whose header text is long plus many items** (Log Viewer: 15 items) at 80x24: still scrollable, nothing hidden. Check in the Task 6 tmux pass.
- **Live values that grow** (counts, versions, "v1.0.2 available"): the 8-char placeholder rule must hold; Task 1 static test enforces it.
- **Plain mode** (`SERVER_MANAGER_UI=plain`): numbered list without tags still returns the right tag. Test `test_plain_notags_returns_tag` (Task 1).
- **dialog** UI: `--no-tags` (not `--notags`). Test `test_dialog_gets_no_tags` (Task 1).
- **Breadcrumbs in Telegram alert texts** (e.g. "Free space: Disk Manager.", "See: Monitor > Services > Failed."): included in Task 6's breadcrumb sweep.

---

### Task 1: UI switch, test runner, static menu check

**Files:**
- Modify: `lib/ui.sh` (`ui_menu`, `ui_checklist`), `tests/run.sh`, `tests/Dockerfile`
- Create: `tests/ui_test.sh`

**Interfaces:**
- Produces:
  - `UI_NOTAGS=1 ui_menu <title> <text> <tag> <item> ...` -> same return as today; tags hidden.
  - `UI_NOTAGS=1 ui_checklist <title> <text> <tag> <item> ON|OFF ...` -> same return; tags hidden.
  - In `tests/ui_test.sh`: `notags_titles <file>` -> prints the titles of calls on lines containing `UI_NOTAGS=1 ui_menu "` or `UI_NOTAGS=1 ui_checklist "`; `assert_notags <file> <title>...`; `test_notag_descriptions_fit` (all files).
  - `tests/run.sh [test_name]` runs every `tests/*_test.sh`; with a name, only files defining that function.

- [ ] **Step 1: Runner and image**

`tests/Dockerfile`: also install `whiptail tmux`. `tests/run.sh`: run each `/src/tests/*_test.sh` in turn inside one `docker run` (`bash -c 'rc=0; for f in /src/tests/*_test.sh; do bash "$f" "$1" || rc=1; done; exit $rc'`). When a test name is given, a file that does not define it prints nothing and passes (`run_tests` with an unknown name must not count it: skip names that `declare -F` does not know).

- [ ] **Step 2: Write the failing tests in `tests/ui_test.sh`** (sources `/src/tests/assert.sh`, `/src/lib/core.sh`, `/src/lib/ui.sh`; `setup_env` sets `TMP_FILE=$(mktemp)` and, after sourcing, overrides `term_size() { H=24; W=80; }` and `backtitle() { echo bt; }` so no terminal is needed)

```bash
_record() { printf '%s\n' "$@" >"$T/args"; echo "${REPLY_TAG:-a}" >&2; }   # whiptail/dialog stub
test_whiptail_gets_notags() {
    UI=whiptail; whiptail() { _record "$@"; }
    UI_NOTAGS=1 ui_menu "T" "text" a "Alpha - first" b "Beta - second" >/dev/null 2>&1
    assert_true "--notags passed" grep -qx -- '--notags' "$T/args"
}
test_tags_shown_by_default() {
    UI=whiptail; whiptail() { _record "$@"; }
    ui_menu "T" "text" a "Alpha" >/dev/null 2>&1
    assert_false "no --notags" grep -qx -- '--notags' "$T/args"
}
test_checklist_notags() {
    UI=whiptail; whiptail() { _record "$@"; }
    UI_NOTAGS=1 ui_checklist "T" "text" a "Alpha" ON >/dev/null 2>&1
    assert_true "--notags passed" grep -qx -- '--notags' "$T/args"
}
test_dialog_gets_no_tags() {
    UI=dialog; dialog() { _record "$@"; }
    UI_NOTAGS=1 ui_menu "T" "text" a "Alpha" >/dev/null 2>&1
    assert_true "--no-tags passed" grep -qx -- '--no-tags' "$T/args"
}
test_notags_62_chars_not_cut() {
    UI=whiptail; whiptail() { _record "$@"; }
    local d="Check now - see which updates are waiting (installs nothing)!"  # 62 chars
    UI_NOTAGS=1 ui_menu "T" "text" check "$d" >/dev/null 2>&1
    assert_true "full text kept" grep -qxF -- "$d" "$T/args"
}
test_plain_notags_returns_tag() {
    UI=plain
    local out; out=$(UI_NOTAGS=1 ui_menu "T" "text" check "Check now - look" auto "Auto - on/off" 2>"$T/screen" <<<"2")
    assert_eq "auto" "$out" "returned tag"
    assert_false "tag not printed" grep -q ' auto ' "$T/screen"
    assert_true "description printed" grep -q 'Auto - on/off' "$T/screen"
}
test_notag_descriptions_fit() { # every UI_NOTAGS=1 menu item in lib/ fits 62 chars
    local bad; bad=$(notag_long_descriptions /src/lib)
    assert_eq "" "$bad" "descriptions over 62 chars"
}
```

Plain mode reads from `/dev/tty`; for the test, `ui_menu` must read from `/dev/tty` only when it exists - add `local in=/dev/tty; [[ -r /dev/tty ]] || in=/dev/stdin` in the plain branches of `ui_menu` and `ui_checklist`.

`notag_long_descriptions <dir>`: for every line containing `UI_NOTAGS=1 ui_menu "` or `UI_NOTAGS=1 ui_checklist "`, read the following continuation lines (while the previous line ends with `\`); from each, take the first double-quoted string after the leading tag word (`^\s*[^ ]+\s+"((\\.|[^"\\])*)"`); replace every `$(...)` (balanced, non-nested is enough), `${...}` and `$name` with `xxxxxxxx`; print `file:line: <len> <text>` when longer than 62.

- [ ] **Step 3: Run, expect failures**

Run: `tests/run.sh`
Expected: selfupdate tests 33/33 ok; ui tests FAIL for `--notags`, `--no-tags`, plain; `test_notag_descriptions_fit` passes (no menu uses the prefix yet) and `test_tags_shown_by_default` passes.

- [ ] **Step 4: Implement in `lib/ui.sh`**

When `${UI_NOTAGS:-}` is 1: add `--notags` (whiptail) / `--no-tags` (dialog) right after `--title ...` in `_box` calls of `ui_menu` and `ui_checklist`; the description width `avail` no longer subtracts the tag width (`W - 12` for menus, `W - 16` for checklists); plain mode prints ` N) <description>` / ` N) [x] <description>`.

- [ ] **Step 5: Run, expect pass**

Run: `tests/run.sh`
Expected: every test in both files `ok`.

- [ ] **Step 6: Commit**

```bash
git add -- lib/ui.sh tests
git commit -m "feat(ui): UI_NOTAGS=1 hides the tag column of a menu" -- lib/ui.sh tests
```

---

### Tasks 2-5: Rewrite the menus, one module group per task

Each task has the same steps; only the file list and the expected titles differ.

**Interfaces:**
- Consumes: `UI_NOTAGS=1` prefix, `assert_notags`, `test_notag_descriptions_fit` (Task 1).

- [ ] **Step 1: Write the failing test** - add to `tests/ui_test.sh` one test per task:

```bash
test_notags_<group>() {
    assert_notags /src/lib/<file> "<Title 1>" "<Title 2>" ...   # one call per file, titles below
}
```

- [ ] **Step 2: Run** `tests/run.sh test_notags_<group>` - Expected: FAIL listing the missing titles.
- [ ] **Step 3: Rewrite** - in the listed files add `UI_NOTAGS=1` to the listed calls, rewrite each item description and the header text per Global Constraints. In mixed menus (named below) keep tags and make the action rows explicit only. Do not touch tags or `case` branches.
- [ ] **Step 4: Run** `tests/run.sh` - Expected: all ok, including `test_notag_descriptions_fit`.
- [ ] **Step 5: Commit** the listed files and `tests/ui_test.sh`: `git commit -m "ui: clear menu text - <group>" -- <files> tests/ui_test.sh`

### Task 2: Monitor, Network, Alerts (`test_notags_monitor_network_alerts`)
- `lib/modules/10-monitor/module.sh`: "Monitor"
- `lib/modules/10-monitor/services.sh`: "Services", "Service: $u"
- `lib/modules/15-network/module.sh`: "Network"
- `lib/modules/15-network/network.sh`: "DNS servers", "Speed test"
- `lib/modules/12-alerts/module.sh`: "Alerts", "Choose alerts", "Alert limits"
- Mixed (keep tags, explicit action text): "Telegram" chat picker (`manual`), "Websites to watch" (`add`, and URL rows' "remove" -> "Stop watching this address").

### Task 3: User Management (`test_notags_users`)
- `lib/modules/20-users/module.sh`: "User Management"
- `lib/modules/20-users/users.sh`: "Password for $1", "Add user (4/4): admin rights", "Delete '$u'", "Edit: $u"
- `lib/modules/20-users/access.sh`: "Access control"
- `lib/modules/20-users/groups.sh`: "Groups"
- `lib/modules/20-users/perms.sh`: "Permissions", "sudo: $u", "ACL" (both: who / rights)
- `lib/modules/20-users/root.sh`: "Root account", "Enable root"
- `lib/modules/20-users/help.sh`: "Help"
- `lib/shared/sshkeys.sh`: "SSH keys: $u"

### Task 4: Security, SSH (`test_notags_security_ssh`)
- `lib/modules/30-security/module.sh`: "Security"
- `lib/modules/30-security/audit.sh`: "Security audit"
- `lib/modules/30-security/firewall.sh`: "Firewall (UFW)", "Firewall: $action", "Block IP addresses"
- `lib/modules/30-security/fail2ban.sh`: "fail2ban"
- `lib/modules/40-ssh/module.sh`: "SSH Manager"
- `lib/modules/40-ssh/ssh.sh`: "SSH port change", "Root login over SSH"
- Firewall "Which port?" keeps `80/tcp` / `443/tcp` meaning in the text ("Web (HTTP) - port 80/tcp").

### Task 5: Logs, Disk, RAM, Optimization, Server Settings, Updates (`test_notags_rest`)
- `lib/modules/50-logs/module.sh`: "Log Viewer"; `lib/modules/50-logs/logs.sh`: "Access log", "Follow live"
- `lib/modules/60-disk/module.sh`: "Disk Manager"; `lib/modules/60-disk/disk.sh`: "File"; `lib/modules/60-disk/cleanup.sh`: "Free disk space"
- `lib/modules/70-ram/module.sh`: "RAM Manager"; `lib/modules/70-ram/ram.sh`: "Memory limits"; `lib/modules/70-ram/swap.sh`: "Swap", "Swap size", "Swappiness"
- `lib/modules/80-optimize/module.sh`: "Optimization"; `lib/modules/80-optimize/check.sh`: "Optimization check"
- `lib/modules/85-system/module.sh`: "Server Settings"; `lib/modules/85-system/system.sh`: "Timezone" (first one only: zone shortcuts), "Date & time", "Language (locale)", "Power"
- `lib/modules/90-update/module.sh`: "Updates"; `lib/modules/90-update/selfupdate.sh`: `tool_menu_label` returns the new form ("Update server-manager - v1.0.2 available" / "Update server-manager (v1.0.1, newest)") and the rollback row text
- `lib/shared/packages.sh`: "Reboot"
- Disk usage explorer ("Disk usage: $dir") stays tagged; its `..` row reads "Up one folder - $(dirname)".
- The two `tool_menu_label` assertions in `tests/selfupdate_test.sh` change to the new strings in this task.

### Task 6: Breadcrumbs and the real-screen check

**Files:** any file with a stale `Menu > Item` reference; `tests/ui_test.sh`

- [ ] **Step 1: Failing test** `test_breadcrumbs_match_items`: a list in the test of breadcrumbs that must exist as item names (built from `grep -rhoE '[A-Z][A-Za-z ]+ > [A-Z][A-Za-z -]+' /src/lib`); for each `A > B`, assert some description in `/src/lib` starts with `B` (case-insensitive) or `B` is a module name / screen title. Print the misses.
- [ ] **Step 2: Run** `tests/run.sh test_breadcrumbs_match_items` - Expected: FAIL listing stale references (or PASS if Tasks 2-5 kept every name - then note it in the ledger).
- [ ] **Step 3: Fix each stale reference** to the shown item name.
- [ ] **Step 4: Run** `tests/run.sh` - Expected: all ok.
- [ ] **Step 5: Real screens** - in the test image: `tmux new -d -x 80 -y 24 'SERVER_MANAGER_UI=whiptail bash /opt/sm/server-manager.sh'`, open each module menu (send its number keys / Enter), `tmux capture-pane -p` each into `$W/screens/`. Expected: no line ending in `..` inside a hidden-tag menu; every item visible or reachable by scrolling.
- [ ] **Step 6: Commit** `git commit -m "ui: menu breadcrumbs match the new item names" -- lib tests/ui_test.sh`
