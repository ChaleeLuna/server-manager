# Docker log limits Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Cap every container's log through Docker's daemon-wide default. Show which containers still have no limit, recreate this tool's own containers on request, and let Disk usage show and shrink big container logs.

**Architecture:** New file `lib/modules/44-docker/logs.sh` reads and writes `daemon.json` with jq and restarts Docker, putting the old file back if Docker fails to start. Menu wiring goes into `menu.sh`. Disk usage (`disk.sh`) gains the log size line and a "Shrink big logs" checklist item.

**Tech Stack:** bash 4+, jq (`dp_need_jq`), docker CLI, systemctl.

**Spec:** `docs/superpowers/specs/2026-12-26-docker-log-limits-design.md`

## Global Constraints

- The menu style is `UI_NOTAGS=1`, items at most 62 characters, breadcrumbs that point to real items, help lines at most 64 characters.
- Defaults: size `10m`, files `3`. Size must match `^[1-9][0-9]*[kmg]$`; files must be 1-20.
- daemon.json path: `DK_DAEMON_JSON` (default `/etc/docker/daemon.json`). The backup goes in `$DK_DAEMON_JSON.bak`.
- Every other key in daemon.json is kept. An invalid JSON file is never changed.
- Big log = over 100 MB (`DK_BIGLOG_MB=100`).
- Tests: `tests/docker_test.sh` (stubs), `tests/run.sh` (all). `tests/e2e_docker.sh` only reads real Docker and never restarts it.
- Commit by path. Messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. daemon.json already holds other settings (`"data-root"`, `"log-opts": {"labels": "x"}`, a `"log-driver": "local"`). Those keys survive, apart from the ones the spec overrides (Task 1 test `test_set_keeps_other_keys`).
2. daemon.json is empty (0 bytes) or contains `{}` / whitespace. Treat it as `{}`, not as invalid (Task 1 test).
3. Docker fails to come back after the restart. The old file is restored, Docker restarted again, and the user told where to look (Task 1 test).
4. A container whose LogPath is empty or unreadable (another log driver, or removed mid-run) doesn't break the size sum or the shrink step (Task 3 test).
5. No Deploy apps, no Database, no cloudflared: "Apply to this tool's containers now" says there is nothing to recreate (Task 2 test).

---

### Task 1: Read and set the limit in daemon.json

**Files:** Create `lib/modules/44-docker/logs.sh`. Test: `tests/docker_test.sh`.

**Interfaces:**
- Produces:
  - `dk_log_state` prints `unlimited` or `<size> x <n>`, taken from the json-file driver's max-size and max-file.
  - `dk_log_set <size> <files>` returns 0 when the limit is set and Docker runs again. Otherwise it returns 1 and sets `DK_REASON`.
  - `dk_no_comeback` prints the running containers whose restart policy is `no`.
- Consumes: `dp_need_jq`, `docker_ready`, `log`.

- [ ] **Step 1: Write the failing tests:**
  - `test_log_state_unlimited_without_file`: no daemon.json gives `unlimited`.
  - `test_log_state_reads_limit`: `{"log-driver":"json-file","log-opts":{"max-size":"10m","max-file":"3"}}` gives `10m x 3`.
  - `test_set_keeps_other_keys`: start from `{"data-root":"/data/docker","log-opts":{"labels":"x"}}`. After `dk_log_set 20m 5`, jq reads `.["data-root"]` as `/data/docker`, `.["log-opts"].labels` as `x`, `.["log-opts"]["max-size"]` as `20m`, `.["log-opts"]["max-file"]` as `"5"` (a string), and `."log-driver"` as `json-file`. The `.bak` file holds the old content, and the systemctl log contains `restart docker`.
  - `test_set_empty_file_is_ok`: a 0-byte daemon.json becomes a valid file with the limit.
  - `test_set_refuses_invalid_json`: with `{bad`, the call returns 1, the file is unchanged, `DK_REASON` contains `not valid JSON`, and systemctl is not called.
  - `test_set_rejects_bad_values`: `dk_log_set 10x 3`, `dk_log_set 10m 0` and `dk_log_set 10m 21` each return 1 and write nothing.
  - `test_set_restores_when_docker_fails`: `docker info` fails after the restart. The call returns 1, daemon.json is back to the old content, systemctl was called with `restart docker` twice, and `DK_REASON` contains `journalctl -u docker -n 50`.
  - `test_no_comeback_lists_policy_no`: the `docker ps` stub replies `a|no` and `b|unless-stopped`, giving exactly `a`.
- [ ] **Step 2: Run** `docker run --rm -v "$PWD:/src:ro" server-manager-test bash /src/tests/docker_test.sh`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement** in `logs.sh`.
  - Validate the input, then call `dp_need_jq`.
  - Read the file: missing or blank becomes `{}`. If `jq -e type=="object"` fails, set `DK_REASON` to "… is not valid JSON - not changed" and stop.
  - Save `.bak`, then write the new content to a temp file in the same folder and `mv` it into place.
  - Run `systemctl restart docker`, then wait up to 30 s for `docker_ready`. If Docker isn't ready, put the `.bak` back and restart again.
  - `dk_no_comeback` uses `docker inspect -f '{{.Name}}|{{.HostConfig.RestartPolicy.Name}}' $(docker ps -q)` (strip the leading `/`); its parser reads `name|policy` lines.
- [ ] **Step 4: Run** `tests/run.sh`. Expected: rc 0.
- [ ] **Step 5: Commit** `feat(docker): set a log limit in daemon.json safely` with `lib/modules/44-docker/logs.sh tests/docker_test.sh`.

### Task 2: Containers without a limit, recreate ours, menu

**Files:** Modify `lib/modules/44-docker/logs.sh` and `lib/modules/44-docker/menu.sh` (new item). Test: `tests/docker_test.sh` and `tests/ui_test.sh`.

**Interfaces:**
- Produces:
  - `dk_unlimited` prints the names of running containers whose `.HostConfig.LogConfig` has no `max-size`.
  - `dk_recreate_ours` recreates the Database (`db_compose up -d --force-recreate`, then `db_wait_healthy`), each Deploy app with a current release (`dp_compose "$(dp_rel_dir)/$cur" up -d --force-recreate --remove-orphans`), and cloudflared (`dp_cfd_compose up -d --force-recreate`). It prints one line per item, `ok` or `FAILED`.
  - `dk_logs_menu`.
- Consumes: Task 1, `db_installed`, `dp_list_apps`, `dp_app_load`, `dp_current`, `dp_cf_ready`.

- [ ] **Step 1: Write the failing tests:**
  - `test_unlimited_lists_no_max_size`: the inspect stub replies `a|map[]` and `b|map[max-file:3 max-size:10m]`, giving exactly `a`.
  - `test_recreate_nothing_says_so`: with no DB, apps or Cloudflare, `dk_recreate_ours` prints `Nothing to recreate`.
  - `test_recreate_app_uses_current_release`: app `shop` with current `20260101-000000-1111111`. The docker log has `-p sm-shop` and `up -d --force-recreate`.
  - `test_menu_set_flow`: answers `set`, `20m`, `5`, `yes`. ui.log contains the `YESNO` restart question naming `a` (stub `dk_no_comeback` gives `a`) and the after-text `only to containers created from now on`.
  - `test_menu_item_shows_state`: the menu.args for the Docker menu contain `Log limits - cap each container's log (now: unlimited)`.
  - Extend `test_notags_docker` with `assert_notags /src/lib/modules/44-docker/logs.sh "Log limits"`.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.**
  - Docker menu item, placed after `ports`: `logs "Log limits - cap each container's log (now: $(dk_log_state))"`. It only works when the state is ready (`_dk_blocked`).
  - `dk_logs_menu` title `Log limits`. Items:
    - `set "Set limit - size per file and number of files"`
    - `list "Containers without a limit (only shows)"`
    - `apply "Apply to this tool's containers now - recreate them"`
  - After a successful set, show the after-text with the `dk_unlimited` list. The exact words: "New limits apply only to containers created from now on. Deploy apps get it on their next deploy; the others with: Docker > Log limits > Apply to this tool's containers now, or by recreating them."
- [ ] **Step 4: Run** `tests/run.sh`. Expected: rc 0, including breadcrumbs.
- [ ] **Step 5: Commit** `feat(docker): log limits menu, unlimited list, recreate this tool's containers`.

### Task 3: Container logs in Disk usage, shrink big logs, help, e2e

**Files:** Modify `lib/modules/44-docker/disk.sh`, `lib/modules/44-docker/help.sh` and `tests/e2e_docker.sh`. Test: `tests/docker_test.sh`.

**Interfaces:**
- Produces:
  - `dk_log_files` prints `name|path|bytes` for every container. Skip it when the path is empty or not a file.
  - `dk_big_logs` prints only the entries over `DK_BIGLOG_MB` MB.
- Consumes: `_dk_human` and `dk_cleanup_menu` (existing).

- [ ] **Step 1: Write the failing tests.** Use real temp files as LogPaths, with an inspect stub replying `name|path`.
  - `test_log_files_skip_missing`: one real file of 5 bytes plus one empty path gives exactly one line, ending `|5`.
  - `test_df_text_shows_container_logs`: the output contains `Container logs`.
  - `test_big_logs_threshold`: with `DK_BIGLOG_MB=0` and a 5-byte file, the file is listed. With 100, it isn't.
  - `test_shrink_big_logs_empties_file`: tick `biglogs` with `DK_BIGLOG_MB=0`. The file size becomes 0 and the file still exists.
  - `test_biglogs_off_by_default`: check.args has `biglogs` followed by `OFF`, and its text contains `log history is lost`.
  - `test_help_mentions_log_limits`: the dk_help text contains `Log limits`, with lines of 64 characters or fewer (the existing help test covers the length).
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.**
  - The checklist item text: `"Shrink big logs - $n over ${DK_BIGLOG_MB} MB, $size; log history is lost"`. Keep it to 62 characters or fewer, and shorten the wording if needed.
  - Shrinking uses `truncate -s 0 <path>`.
  - In `e2e_docker.sh`, add `check "log state readable" bash -c '[[ -n $1 ]]' _ "$(dk_log_state)"` and `check "log files readable" …` for the smtest-web container. Read only; no restart.
- [ ] **Step 4: Run.**
  - `tests/run.sh`. Expected: rc 0.
  - The e2e command from the Docker menu plan. Expected: `---- 0 failure(s)`, with no smtest leftovers.
- [ ] **Step 5: Commit** `feat(docker): container log sizes and shrink big logs in Disk usage`.
