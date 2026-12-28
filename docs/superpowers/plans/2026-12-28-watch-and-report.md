# Watch and Report Implementation Plan (round 3)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** add container alerts, a disk-full forecast, a weekly restore test and a short morning report to the Alerts module.

**Architecture:**
- Everything hangs off the existing 2-minute `--alerts-run` pass in `lib/modules/12-alerts/`, in four new files: `containers.sh`, `forecast.sh`, `restoretest.sh` and `report.sh`.
- Problems go through `alert_problem` / `_al_resolve`.
- The restore test is the only slow part. It runs as its own detached process (`--restore-test`), with its own lock and a 2-hour timeout.

**Tech Stack:** bash 4, coreutils, awk, flock, `timeout`, docker CLI (`docker inspect -f`), psql/pg_restore inside the `server-manager-postgres` container, gpg (through the existing `sb_open`).

**Spec:** `docs/superpowers/specs/2026-12-28-watch-and-report-design.md` (approved)

## Global Constraints
- **Code:**
  - bash only, no python, no new packages;
  - container data from `docker inspect -f` formats, not jq;
  - the 2-minute pass uses one `docker ps -a -q` and one `docker inspect` for all containers.
- **UI:**
  - `UI_NOTAGS=1` menus;
  - item lines at most 62 characters (a `$var` counts as 8), help lines at most 64;
  - English UI;
  - breadcrumbs ("A > B") name real items: `stale_breadcrumbs` in `tests/ui_test.sh`.
- **New settings** go in `AL_KEYS`, with validation in `alerts_load`:
  - `A_DOCKER` (default 1)
  - `A_FORECAST` (default 1)
  - `FORECAST_DAYS` (default 14, 1-365)
  - `RESTORE_TEST` (default `Sun 05:00`; `off` or `Day HH:MM`, Day one of Mon Tue Wed Thu Fri Sat Sun)
- **Restore test safety:**
  - it only creates and drops `smtest_*` databases;
  - any other name is refused;
  - it never drops an `smtest_*` that it did not create.
- **Restore test limits:**
  - dump bigger than 5 GB (5368709120 bytes) → `SKIPPED (too big to test weekly)`;
  - free space on the Docker data root must be at least 2 × dump + 500 MB (524288000 bytes);
  - whole run at most 2 h (`RT_TIMEOUT=7200`) → `FAILED (took longer than 2 hours)`;
  - Database lock: `flock -w 600` per database, released between databases.
- **Scheduled `--db-backup`** waits for the Database lock with `flock -w 3600`. If it still cannot get it, it fails loudly with `could not get the Database lock`. The menu Backup keeps `flock -n`.
- **Nothing in this round runs while Alerts are OFF.** The menu says so next to each new setting.
- **Tests:**
  - unit tests with stubs, run in the Docker test image;
  - single file: `docker run --rm -v "$PWD:/src:ro" server-manager-test bash /src/tests/<file>.sh [test]`;
  - whole suite: `tests/run.sh`;
  - no test starts or stops real containers, or touches users or Docker on the developer's machine.
- **Commits:** by path. Each message ends with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never commit `docs/.DS_Store`.

## Review Focus
1. **Inspect output edge cases:**
   - container names with `.`, `_` and `-`, and the leading `/` from `docker inspect .Name`: keys must be safe (`_al_safe`), and texts must show the bare name;
   - a container with no healthcheck (empty health field) must not count as unhealthy.
   - Test: `test_ct_names_and_no_health` (Task 3).
2. **`docker inspect` failing in the middle of a pass** (the daemon restarts between `ps` and `inspect`): open `ct-*` problems must be kept, not resolved. Test: `test_ct_inspect_failure_keeps_open_alerts` (Task 3).
3. **A real database whose name already starts with `smtest_`,** next to a database it would collide with (e.g. `shop` and `smtest_shop`): it must never be dropped. Test: `test_rt_never_drops_foreign_smtest` (Task 6).
4. **Disk history edge cases:** a mount that disappears, or a disk that was resized. The forecast uses the newest size, and a missing mount is just not shown. Test: `test_forecast_resized_disk_uses_new_size` (Task 4).
5. **A missing or very large `$LOG_FILE`:**
   - the morning report shows zeros and never fails;
   - it reads only the tail (`tail -n 5000`).
   - Test: `test_report_without_log_file` (Task 7).

---

### Task 1: New settings and the alerts test file

**Files:**
- Modify: `lib/modules/12-alerts/alerts.sh` (`AL_KEYS`, `alerts_defaults`, `alerts_load`, `_al_check_on`)
- Create: `tests/alerts_test.sh`

**Interfaces:**
- Produces:
  - variables `A_DOCKER`, `A_FORECAST`, `FORECAST_DAYS` and `RESTORE_TEST`;
  - `_al_check_on` maps:
    - `disk-forecast-*` → `A_FORECAST` (this case comes **before** `disk-*`);
    - `ct-*` and `docker-down` → `A_DOCKER`;
  - the test harness `setup_env` in `tests/alerts_test.sh`, which later tasks extend.

- [ ] **Step 1: Write the harness and failing tests**

`tests/alerts_test.sh`:
- **Shape:** copy the shape of `tests/docker_test.sh`. Source `core.sh`, every `lib/shared/*.sh`, and the non-`module.sh` files of `12-alerts`, `44-docker`, `45-database`, `47-deploy`, `48-backup` and `60-disk`.
- **Paths:** set `CONF_DIR`, `STATE_DIR`, `LOG_FILE`, `CACHE_DIR`, `DB_DIR`/`DB_COMPOSE`, `DP_APPS_DIR`, `SB_DIR`, `SB_KEY` and `DB_BACKUP_DIR` under `$T`, then `AL_CONF=$CONF_DIR/alerts.conf AL_STATE=$STATE_DIR/alerts`.
- **Command stubs:** recording stubs `docker`, `systemctl` and `timeout`. Each one logs and calls `_<cmd>_reply`.
- **Telegram stubs:**
  - `tg_send()` appends `$1` to `$T/tg.log` and returns 0;
  - `tg_load()` returns 0;
  - `_al_host()` prints `host`.
- **UI stubs:** the same `_answer` UI stubs as `docker_test.sh`.
- **Helper:** `_only <A_KEY...>` sets every `A_*` to 0, then the named ones to 1, and calls `alerts_save`. Tests use it so that alerts_run does not touch the real RAM, CPU or URL checks.
- End the file with `[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"`.

```bash
test_new_settings_defaults() {
    alerts_load
    assert_eq 1 "$A_DOCKER" "docker on"; assert_eq 1 "$A_FORECAST" "forecast on"
    assert_eq 14 "$FORECAST_DAYS" "days"; assert_eq "Sun 05:00" "$RESTORE_TEST" "restore test"
}
test_new_settings_validated() {
    printf 'FORECAST_DAYS=0\nRESTORE_TEST=Sunday 5\nA_DOCKER=0\n' >"$AL_CONF"; alerts_load
    assert_eq 14 "$FORECAST_DAYS" "0 refused"; assert_eq "Sun 05:00" "$RESTORE_TEST" "bad day refused"; assert_eq 0 "$A_DOCKER" "read"
    printf 'FORECAST_DAYS=365\nRESTORE_TEST=off\n' >"$AL_CONF"; alerts_load
    assert_eq 365 "$FORECAST_DAYS" "365 ok"; assert_eq off "$RESTORE_TEST" "off ok"
    printf 'FORECAST_DAYS=366\nRESTORE_TEST=Wed 23:59\n' >"$AL_CONF"; alerts_load
    assert_eq 14 "$FORECAST_DAYS" "366 refused"; assert_eq "Wed 23:59" "$RESTORE_TEST" "Wed ok"
}
test_settings_saved_round_trip() {
    alerts_load; RESTORE_TEST="Mon 03:15"; alerts_save; RESTORE_TEST=x; alerts_load
    assert_eq "Mon 03:15" "$RESTORE_TEST" "value with a space survives"
}
test_check_on_new_keys() {
    alerts_load; A_DISK=1 A_FORECAST=0 A_DOCKER=1
    assert_false "forecast key is not a disk key" _al_check_on disk-forecast-_
    assert_true "disk key" _al_check_on disk-_
    assert_true "ct key" _al_check_on ct-down-web
    assert_true "docker-down" _al_check_on docker-down
}
```

- [ ] **Step 2: Run, expect FAIL**

Run: `docker build -q -t server-manager-test tests >/dev/null; docker run --rm -v "$PWD:/src:ro" server-manager-test bash /src/tests/alerts_test.sh`
Expected: the 4 tests FAIL (empty values; `_al_check_on` maps `disk-forecast-_` to `A_DISK`).

- [ ] **Step 3: Implement the settings in `alerts.sh`**
- Add `A_DOCKER A_FORECAST FORECAST_DAYS RESTORE_TEST` to `AL_KEYS`.
- Add the defaults above.
- Validation:
  - `FORECAST_DAYS`: `^[0-9]{1,3}$` and 1-365.
  - `RESTORE_TEST`: `off`, or `^(Mon|Tue|Wed|Thu|Fri|Sat|Sun) ([01][0-9]|2[0-3]):[0-5][0-9]$`.
  - `A_DOCKER` and `A_FORECAST` are already covered by the `A_*` case.
- `_al_check_on`: add `disk-forecast-*) (( A_FORECAST ))` **above** `disk-*`, and add `ct-*|docker-down) (( A_DOCKER ))`.

- [ ] **Step 4: Run, expect PASS**

Same command. Expected: `---- 4/4 passed`.

- [ ] **Step 5: Commit**

```bash
git add tests/alerts_test.sh lib/modules/12-alerts/alerts.sh
git commit -m "feat(alerts): settings for containers, forecast, restore test" -- tests/alerts_test.sh lib/modules/12-alerts/alerts.sh
```

---

### Task 2: "Stopped on purpose" markers

**Files:**
- Modify: `lib/shared/docker.sh`, `lib/modules/44-docker/containers.sh` (`_dk_do`), `lib/modules/45-database/docker.sh` (`db_start`, `db_stop`, `db_restart`), `lib/modules/47-deploy/release.sh` (`dp_up`)
- Test: `tests/docker_test.sh`

**Interfaces:**
- Produces, in `lib/shared/docker.sh`:
  - `DK_STOPPED_DIR="$STATE_DIR/stopped-on-purpose"`. Set it inside the functions as `${DK_STOPPED_DIR:-$STATE_DIR/stopped-on-purpose}`, because tests change `STATE_DIR` after the files are sourced.
  - `docker_mark_stopped <name>`: creates the file.
  - `docker_unmark_stopped <name...>`: removes the files.
  - `docker_stopped_on_purpose <name>`: 0 when the file exists.
  - A name is accepted only when it matches `^[A-Za-z0-9][A-Za-z0-9_.-]*$`; any other name is ignored.

- [ ] **Step 1: Failing tests in `tests/docker_test.sh`**

```bash
test_stop_marks_and_start_clears() {
    _dk_do stop web; assert_true "marked" docker_stopped_on_purpose web
    _dk_do start web; assert_false "cleared" docker_stopped_on_purpose web
    _dk_do stop web; _dk_do restart web; assert_false "restart clears" docker_stopped_on_purpose web
}
test_failed_stop_does_not_mark() {
    _docker_reply() { [[ $1 == stop ]] && return 1; return 0; }
    _dk_do stop web; assert_false "not marked" docker_stopped_on_purpose web
}
test_db_stop_marks_db_start_clears() {
    mkdir -p "$DB_DIR"; touch "$DB_COMPOSE"
    db_stop; assert_true "db marked" docker_stopped_on_purpose "$DB_CT"
    db_wait_healthy() { return 0; }; db_start; assert_false "db cleared" docker_stopped_on_purpose "$DB_CT"
}
test_deploy_up_clears_app_containers() {
    docker_mark_stopped sm-shop-web-1
    _docker_reply() { [[ $* == *" ps -a --format"* ]] && echo sm-shop-web-1; return 0; }
    dp_up shop; assert_false "cleared after deploy" docker_stopped_on_purpose sm-shop-web-1
}
test_marker_refuses_bad_names() {
    docker_mark_stopped "../x"; assert_eq "" "$(ls "$STATE_DIR/stopped-on-purpose" 2>/dev/null)" "nothing written"
}
```

- [ ] **Step 2: Run, expect FAIL**

Run: `docker run --rm -v "$PWD:/src:ro" server-manager-test bash /src/tests/docker_test.sh`
Expected: the 5 new tests FAIL (`docker_stopped_on_purpose: command not found`). The 70 old tests pass.

- [ ] **Step 3: Implement**
- Add the three helpers to `lib/shared/docker.sh`.
- `_dk_do`: after a successful `stop`, mark the container; after a successful `start` or `restart`, unmark it.
- `db_stop` marks `$DB_CT` on success. `db_start` and `db_restart` unmark it on success.
- `dp_up <app>`: after `up -d`, run `dp_compose "$1" ps -a --format '{{.Name}}'` and unmark every name it prints. Keep `dp_up`'s return code from `up -d`.

- [ ] **Step 4: Run, expect PASS**

Run `docker_test.sh` again, then `db_test.sh` and `deploy_test.sh`. Expected: all pass (75, 76 and 127).

- [ ] **Step 5: Commit**

```bash
git commit -m "feat(docker): remember containers stopped on purpose" -- lib/shared/docker.sh lib/modules/44-docker/containers.sh lib/modules/45-database/docker.sh lib/modules/47-deploy/release.sh tests/docker_test.sh
```

---

### Task 3: Container alerts

**Files:**
- Create: `lib/modules/12-alerts/containers.sh`
- Modify: `lib/modules/12-alerts/alerts.sh` (call it from `alerts_checks`)
- Test: `tests/alerts_test.sh`

**Interfaces:**
- Consumes:
  - `docker_stopped_on_purpose` (Task 2);
  - `docker_ready` and `_dk_have_cmd` (from shared);
  - `db_installed`, `dp_cf_ready`, `dp_list_apps`, `DB_CT`, `DP_CFD_CT`.
- Produces:
  - `al_containers_check`: raises `ct-loop-<n>`, `ct-health-<n>`, `ct-down-<n>` and `docker-down`. It is called by `alerts_checks` when `(( A_DOCKER ))`.
  - `al_docker_needed`: 0 when the Database is installed, Cloudflare is connected, or an app exists.
  - `al_ct_problem_count`: the number of active `ct-*` keys, used by Task 7.

**Rules (from the spec):**
- **One inspect for all containers:**
  - `ids=$(docker ps -a -q)`;
  - then `docker inspect -f '{{.Name}}|{{.State.Status}}|{{.State.Restarting}}|{{.State.ExitCode}}|{{.State.OOMKilled}}|{{if .State.Health}}{{.State.Health.Status}}{{end}}|{{.RestartCount}}|{{.HostConfig.RestartPolicy.Name}}' $ids`;
  - strip the leading `/` from the name.
- **Crash loop:**
  - Per container, `$AL_STATE/ct-restarts/<safe name>` holds `epoch count` lines. Append the current one, and drop lines older than 600 s.
  - If the new count is lower than a stored one (the container was re-created), start the file over.
  - It is a loop when `newest count - oldest count >= 3`. `<k>` in the text is that difference.
  - Separately, `$AL_STATE/ct-restarting/<safe name>` is created when `Restarting` is `true`. If it already existed, that is also a loop, with `<k>` set to the window's difference. The file is removed when `Restarting` is `false`.
- **Unhealthy:** the health field is exactly `unhealthy`.
- **Down:** all of these must hold:
  - status `exited` or `dead`;
  - policy `always`, `unless-stopped` or `on-failure`;
  - not `docker_stopped_on_purpose`;
  - an exit code outside {0, 143, 137}, or `OOMKilled` is `true`.
- **Missing own containers:**
  - `db_installed` and no `$DB_CT` → `ct-down-$DB_CT`: `Container <n> is missing. Start it: Database > Start.`
  - `dp_cf_ready` and no `$DP_CFD_CT` → `ct-down-$DP_CFD_CT`: `Container <n> is missing. Start it: Deploy > Cloudflare.`
- **Docker installed but not answering** (`_dk_have_cmd && ! docker_ready`, or `docker ps` or `docker inspect` failing):
  - add every active `ct-*` key to `AL_SEEN`, so they stay open and nothing is resolved;
  - raise `docker-down` only when `al_docker_needed`;
  - return.
- **Docker not installed:** do nothing. Open `ct-*` keys resolve normally.
- **Message texts:** exactly as in the spec table. For the docker-down problem, use `Docker is not running - containers are not checked. See: Docker > Start Docker.`
  - *Ruling:* the spec's `Docker > Service` is not a real menu item. The real item is `Start Docker` (`44-docker/menu.sh:45`).
- **Missing-container text:**
  - *Ruling:* the spec's combined pointer `Database > Start / Deploy > Cloudflare` is split into one pointer per container.

- [ ] **Step 1: Failing tests**

The `docker` stub answers `ps -a -q` with ids and `inspect` with lines from `$T/inspect` (the test writes them). A helper `_pass` runs `AL_SEEN=(); AL_REPORT=(); al_containers_check; _al_resolve`.

```bash
test_ct_down_crash_alerts()            # "/web|exited|false|1|false||0|unless-stopped" -> tg.log has "Container web is down (exit 1)"
test_ct_down_oom_says_out_of_memory()  # exit 137 + OOMKilled true -> "(exit 137, out of memory)"
test_ct_clean_stop_from_shell_is_quiet()   # exited, exit 143, unless-stopped, no marker -> no message
test_ct_stopped_on_purpose_is_quiet()  # exit 1 + docker_mark_stopped web -> no message
test_ct_policy_no_is_never_down()      # exit 1, policy no -> no message
test_ct_unhealthy()                    # health unhealthy -> "Container web is unhealthy (its healthcheck fails)"
test_ct_restart_loop_by_count()        # pass 1 RestartCount 2, pass 2 (same window) RestartCount 5 -> "keeps restarting (3 restarts in 10 min)"
test_ct_restarting_two_passes()        # Restarting true on pass 1: no message; on pass 2: message
test_ct_recreated_container_resets_count()  # pass 1 count 9, pass 2 count 0 -> no loop alert
test_ct_removed_container_resolves()   # pass 1 down, pass 2 not in ps -> "RESOLVED" in tg.log
test_ct_own_db_missing()               # touch $DB_COMPOSE, ps lists nothing -> "Container server-manager-postgres is missing. Start it: Database > Start."
test_ct_docker_down_keeps_open_alerts()     # pass 1 down alert; pass 2 docker info fails -> no RESOLVED, no new ct message
test_ct_docker_down_alert_only_when_needed()  # docker info fails, nothing installed -> no docker-down; with $DB_COMPOSE -> "Docker is not running"
test_ct_inspect_failure_keeps_open_alerts()   # pass 2: ps ok, inspect exits 1 -> no RESOLVED
test_ct_names_and_no_health()          # "/my.app_1-x|running|false|0|false||0|always" -> no message; key file name has no "/"
test_ct_off_when_a_docker_0()          # _only A_DISK; alerts_run -> docker inspect never called
```

Each test asserts on `$T/tg.log` with `assert_contains` / `assert_not_contains` and the exact texts above.

- [ ] **Step 2: Run, expect FAIL**

Run: `docker run --rm -v "$PWD:/src:ro" server-manager-test bash /src/tests/alerts_test.sh`
Expected: the new tests FAIL (`al_containers_check: command not found`).

- [ ] **Step 3: Implement `containers.sh` and the call in `alerts_checks`**

Add this at the end of the problem checks (before `# ---- events`):
`(( A_DOCKER )) && al_containers_check`

- [ ] **Step 4: Run, expect PASS**

Same command. Expected: all `alerts_test.sh` tests pass.

- [ ] **Step 5: Commit**

```bash
git add lib/modules/12-alerts/containers.sh
git commit -m "feat(alerts): container down, restart loop, unhealthy, Docker not running" -- lib/modules/12-alerts/containers.sh lib/modules/12-alerts/alerts.sh tests/alerts_test.sh
```

---

### Task 4: Disk-full forecast

**Files:**
- Create: `lib/modules/12-alerts/forecast.sh`
- Modify: `lib/modules/12-alerts/alerts.sh` (`alerts_checks`), `lib/modules/60-disk/disk.sh` (`disks_overview`)
- Test: `tests/alerts_test.sh`

**Interfaces:**
- Produces:
  - `AL_DISK_HISTORY="$STATE_DIR/disk-history"`. Resolve it inside the functions as `${AL_DISK_HISTORY:-$STATE_DIR/disk-history}`.
  - `_al_disk_bytes`: lines `<mount> <used bytes> <size bytes>`. It uses `df -PB1` with the same `-x` excludes as `disk_usage_list`. Tests override it.
  - `al_disk_sample`: adds today's lines once a day. It is skipped when the newest line already carries today's date. It drops lines older than 30 days.
  - `al_forecast <mount>`: prints one of:
    - `few <n_days>`
    - `flat 0 <n_days>`
    - `grow <days_left> <bytes_per_day>`
  - `al_forecast_text <mount>`: prints `full in ~<d> days`, `not growing` or `forecast after 3 days of data`.

**Algorithm (`al_forecast`):**
- **Samples:** take the samples of `<mount>` whose date is within the last 14 days, today included. Then:
  - `n` = number of distinct dates. When `n < 3`, print `few n`.
  - x = days since the epoch (`date -d <date> +%s / 86400`), y = used bytes.
- **Slope:** ordinary least squares in awk: `slope = (n·Σxy − Σx·Σy) / (n·Σx² − (Σx)²)`.
- **Result:**
  - `slope < 1048576` → `flat`.
  - Otherwise `days_left = int((size_newest − used_newest) / slope + 0.5)`, using the newest sample's size and used.

**Wiring:**
- In `alerts_checks`, when `(( A_FORECAST ))`:
  - run `al_disk_sample`;
  - then, for each mount in today's samples, when the state is `grow` and `days_left < FORECAST_DAYS`, call:
    `alert_problem "disk-forecast-$m" "Disk $m will be full in about $d days (grows $(human_kb $(( bpd / 1024 )))/day). Free space: Disk Manager."`
- **Disk Manager:** `disks_overview` adds a section after FILESYSTEMS, only `if declare -F al_forecast_text >/dev/null`:
  - heading `FORECAST (at the current rate)`;
  - one line per mount: `  <mount padded to 20> <al_forecast_text>`.

- [ ] **Step 1: Failing tests**

A helper `_hist <mount> <size> <used per day, oldest first...>` writes one line per day, ending today, with `date -d "-N days" +%F`.

```bash
test_forecast_needs_3_days()           # 2 samples -> al_forecast_text = "forecast after 3 days of data"; no alert
test_forecast_not_growing()            # flat usage 5 days -> "not growing"
test_forecast_grows()                  # size 100G, used 80G,81G,82G,83G,84G (1G/day) -> "full in ~16 days"
test_forecast_alert_under_limit()      # same data, FORECAST_DAYS=20, _only A_FORECAST, alerts_run -> tg.log "Disk / will be full in about 16 days (grows 1.0G/day). Free space: Disk Manager."
test_forecast_no_alert_over_limit()    # FORECAST_DAYS=14 -> no message
test_forecast_resolves()               # alert raised, then history flattened -> RESOLVED
test_forecast_sample_once_a_day()      # al_disk_sample twice -> one line per mount for today
test_forecast_keeps_30_days()          # a 40-day-old line is gone after al_disk_sample
test_forecast_resized_disk_uses_new_size()  # size 100G for 4 days then 200G today -> days_left from 200G
test_forecast_key_does_not_trip_disk_pct()  # A_DISK=0, forecast alert active -> it is not resolved as a disk-* key
test_disk_overview_shows_forecast()    # disks_overview -> ui.log contains "FORECAST (at the current rate)" and "full in ~16 days"
```

- [ ] **Step 2: Run, expect FAIL**

Expected: the new tests FAIL (`al_forecast: command not found`).

- [ ] **Step 3: Implement `forecast.sh`, the wiring and the Disk Manager section**

- [ ] **Step 4: Run, expect PASS**

Run `alerts_test.sh`. Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add lib/modules/12-alerts/forecast.sh
git commit -m "feat(alerts): disk-full forecast" -- lib/modules/12-alerts/forecast.sh lib/modules/12-alerts/alerts.sh lib/modules/60-disk/disk.sh tests/alerts_test.sh
```

---

### Task 5: The scheduled Database backup waits for the lock

**Files:**
- Modify: `lib/modules/45-database/backup.sh` (`db_with_lock`, `db_backup_cli`)
- Test: `tests/db_test.sh`

**Interfaces:**
- Produces: `db_with_lock` honours `DB_LOCK_WAIT` (seconds).
  - **Unset:** `flock -n`, as today. It exits 2 with the "A backup is running" message.
  - **Set:** `flock -w "$DB_LOCK_WAIT"`. On timeout it calls `_db_fail_run "could not get the Database lock (busy for over $(( DB_LOCK_WAIT / 60 )) min)"` and exits 1.
- `db_backup_cli` sets `DB_LOCK_WAIT=${DB_LOCK_WAIT:-3600}`.
- Task 6 relies on this: its per-database lock can never make the nightly backup vanish without a word.

- [ ] **Step 1: Failing tests**

```bash
test_scheduled_backup_fails_loudly_when_locked() {
    ( flock 9; sleep 3 ) 9>>"$STATE_DIR/db-backup.lock" & sleep 0.3
    DB_LOCK_WAIT=1 db_backup_cli; assert_eq 1 $? "failed"
    assert_contains "$(cat "$STATE_DIR/db-last-backup")" "FAILED could not get the Database lock" "recorded"
    assert_contains "$(cat "$T/tg.log")" "could not get the Database lock" "Telegram"
    wait
}
test_menu_backup_still_gives_up_at_once() {
    ( flock 9; sleep 3 ) 9>>"$STATE_DIR/db-backup.lock" & sleep 0.3
    db_backup_run; assert_eq 2 $? "busy"
    assert_contains "$(cat "$T/ui.log")" "A backup is running" "message"
    wait
}
```

Adapt the stub names to `db_test.sh`'s harness: its Telegram log and ui log.

- [ ] **Step 2: Run, expect FAIL** (the first test gets rc 2 and no `db-last-backup`).

Run: `docker run --rm -v "$PWD:/src:ro" server-manager-test bash /src/tests/db_test.sh`

- [ ] **Step 3: Implement.**

- [ ] **Step 4: Run, expect PASS.** Expected: 78/78.

- [ ] **Step 5: Commit**

```bash
git commit -m "fix(database): scheduled backup waits for the lock and never skips silently" -- lib/modules/45-database/backup.sh tests/db_test.sh
```

---

### Task 6: Weekly restore test

**Files:**
- Create: `lib/modules/12-alerts/restoretest.sh`
- Modify:
  - `server-manager.sh`: the flags `--restore-test` and `--restore-test-work`, which go in the plain-UI list and the dispatch, plus the header comment;
  - `lib/modules/12-alerts/alerts.sh`: `alerts_run` starts the test when it is due.
- Test: `tests/alerts_test.sh`

**Interfaces:**
- Consumes:
  - `db_with_lock` semantics (Task 5);
  - `db_installed`, `db_have_docker`, `db_state`, `db_list_dbs`, `db_local_backups`, `db_sql`, `db_db_exists`, `db_drop_db`, `db_valid_name`, `DB_CT`, `DB_BACKUP_DIR`;
  - `sb_key_have`, `sb_local_list`, `sb_open`, `sb_manifest`, `SB_DIR`, `SB_KEY`;
  - `alert_event`, `tg_load`.
- Produces:
  - Constants: `RT_TIMEOUT=7200`, `RT_MAX_BYTES=5368709120`, `RT_SPARE=524288000`.
  - Paths, resolved inside the functions from `STATE_DIR`:
    - `RT_LAST=$STATE_DIR/restore-test-last`
    - `RT_LOCK=$STATE_DIR/restore-test.lock`
    - `RT_MADE=$STATE_DIR/restore-test-made`: names this tool created and has not dropped yet.
  - `rt_due`: 0 when a run is due. It uses the marker `$AL_STATE/restore_test_at`, the epoch of the last start.
    - When the marker is missing, it writes the current time and returns 1, so a run never starts the moment the test is switched on.
    - The algorithm:
      - `days_back = (today_dow − set_dow + 7) % 7`;
      - `due_at = date -d "today − days_back days HH:MM"`;
      - if `due_at > now`, subtract 7 days;
      - it is due when `marker < due_at`.
    - It always returns 1 when `RESTORE_TEST == off`.
  - `rt_start`: writes the marker as now, then calls `_rt_spawn`. `_rt_spawn` runs `setsid nohup /bin/bash "$BASE_DIR/server-manager.sh" --restore-test >/dev/null 2>&1 &`; tests override it.
  - `rt_cli`: the `--restore-test` flag.
    - It takes `flock -n` on `RT_LOCK`. If the lock is busy, it prints `a restore test is already running` and returns 0.
    - Otherwise it runs `_rt_work_cmd`, which is `timeout "$RT_TIMEOUT" /bin/bash "$BASE_DIR/server-manager.sh" --restore-test-work`.
    - On rc 124 it writes the result `FAILED took longer than 2 hours` and sends the ❌ message.
    - It prints the result line.
  - `rt_work`: the `--restore-test-work` flag. It runs the database part and the server-backup part, writes `RT_LAST` and sends ❌ on failure. When there is nothing to test, it writes nothing and sends nothing.
  - `rt_last`: prints `RT_LAST`'s line, or nothing. Tasks 7 and 8 use it.
  - `_rt_test_name <db>`: `smtest_${db:0:56}`.
  - `_rt_drop <name>`: refuses unless the name matches `^smtest_` **and** is listed in `RT_MADE`. Otherwise it calls `db_drop_db` and removes the name from `RT_MADE`.

**The database part, per database `d`:**
- Take the databases from `db_list_dbs`. Skip names that begin with `smtest_`.
- Only when PostgreSQL is installed, `db_have_docker` and the state is `healthy`.
- Newest dump: `db_local_backups | grep -E "^${d}_${DB_STAMP_RE}\.dump$" | head -n1`. When there is none, the result is `SKIPPED d - no local backup`.
- Dump size > `RT_MAX_BYTES` → `SKIPPED d - too big to test weekly`.
- Free check:
  - `root=$(docker info -f '{{.DockerRootDir}}')`;
  - free = `df -PB1 "$root"` available;
  - when free < 2 × size + `RT_SPARE` → `SKIPPED d - not enough free disk`.
- Then, under `( flock -w 600 9 || exit 3; ... ) 9>>"$STATE_DIR/db-backup.lock"`. When the lock is not free, the result is `SKIPPED d - the Database was busy`.
  1. `n=$(_rt_test_name d)`.
  2. If `n` exists:
     - in `RT_MADE` → `_rt_drop` it (a leftover from a crashed run);
     - not in `RT_MADE` → `SKIPPED d - a database named n already exists`, and stop here.
  3. Append `n` to `RT_MADE`, then run `CREATE DATABASE n;` with `db_sql`.
  4. `docker exec -i "$DB_CT" pg_restore -U postgres --no-owner --no-privileges -d n <dump`.
     - Non-zero → `FAILED d - pg_restore failed`.
  5. Count the dump's tables: `docker exec -i "$DB_CT" pg_restore --list <dump | awk '!/^;/ && $4 == "TABLE"' | wc -l`.
  6. Count the restored tables with `db_sql n`: `SELECT count(*) FROM pg_tables WHERE schemaname NOT IN ('pg_catalog','information_schema');`.
     - The counts differ → `FAILED d - <got> of <want> tables`.
  7. When `want > 0`, run `ANALYZE;` and then `SELECT count(*) FROM pg_class c JOIN pg_namespace s ON s.oid = c.relnamespace WHERE c.relkind IN ('r','p') AND s.nspname NOT IN ('pg_catalog','information_schema') AND c.reltuples > 0;`.
     - Result 0 → `FAILED d - every table is empty`.
  8. Always `_rt_drop n`, on success and on failure.

**The server-backup part:**
- Only when `sb_key_have` and `sb_local_list` has a file.
- `dir=$(mktemp -d)`, `chmod 700`.
- `sb_open "$SB_DIR/<newest>" "$(cat "$SB_KEY")" "$dir"`:
  - it fails → `FAILED server backup - $SB_REASON`;
  - otherwise, for each part in `$(sb_manifest "$dir" PARTS)`, the part must exist as `$dir/<part>`. A missing one → `FAILED server backup - part <p> missing`.
- `rm -rf "$dir"` always.

**Result:**
- `RT_LAST` = `<date '+%F %H:%M'> OK|FAILED|SKIPPED <details>`:
  - FAILED when any part failed;
  - OK when at least one passed and none failed;
  - SKIPPED when only skips.
- Details:
  - OK: `2 databases, server backup`, followed by `; skipped: shop - too big to test weekly` when there were skips;
  - FAILED: the failure texts, joined by `; `.
- On FAILED, when `tg_load` works: `alert_event "❌" "Restore test FAILED: <first failure what> - <why>. The backups may not be usable."`

**Wiring in `alerts_run`:** after `_al_resolve`, run `rt_due && rt_start && AL_REPORT+=("restore test started")`.

- [ ] **Step 1: Failing tests**

The tests need more stubs:
- `docker` stub branches:
  - `exec -i ... psql`: reads the SQL on stdin and answers from `_sql_reply`;
  - `exec -i ... pg_restore --list`: prints `$T/list`;
  - `exec -i ... pg_restore -U`: returns `$PGR_RC`;
  - `info -f`: prints `$T`.
- `df`: overridden through a `_rt_free_bytes` function that tests redefine.
- Dumps: tests create them with `truncate -s`.

```bash
test_rt_due_not_on_first_enable()       # no marker -> rt_due false, marker written
test_rt_due_after_set_time()            # marker 8 days ago, RESTORE_TEST set to yesterday's day 00:00 -> due
test_rt_not_due_twice_a_week()          # marker = now -> not due
test_rt_off_never_due()
test_rt_ok_two_databases()              # 2 dbs, list with 3 TABLE lines, tables=3, rows=1 -> RT_LAST "OK 2 databases"; no tg message
test_rt_table_count_mismatch_fails()    # tables=2 of 3 -> RT_LAST "FAILED shop - 2 of 3 tables"; tg "Restore test FAILED: shop - 2 of 3 tables. The backups may not be usable."
test_rt_empty_tables_fail()             # rows=0 -> "every table is empty"
test_rt_always_drops_test_db()          # pg_restore fails -> DROP DATABASE smtest_shop was sent; RT_MADE empty
test_rt_too_big_skipped()               # dump size 5368709121 -> "skipped: shop - too big to test weekly"; no CREATE DATABASE
test_rt_low_disk_skipped()              # _rt_free_bytes = 2*size + 524288000 - 1 -> "not enough free disk"
test_rt_never_drops_foreign_smtest()    # smtest_shop exists, not in RT_MADE -> no DROP sent; SKIPPED "a database named smtest_shop already exists"
test_rt_drops_own_leftover_first()      # smtest_shop exists and is in RT_MADE -> DROP sent before CREATE
test_rt_refuses_non_smtest_name()       # _rt_drop shop -> returns 1, no DROP sent
test_rt_long_db_name()                  # 63-char db -> test name is 63 chars, db_valid_name passes
test_rt_server_backup_ok()              # sb_open stub fills dir with manifest PARTS="tool users" and both folders -> "server backup" in OK details
test_rt_server_backup_missing_part()    # PARTS="tool users", only tool/ -> FAILED "server backup - part users missing"
test_rt_nothing_to_test_sends_nothing() # no DB, no key -> no RT_LAST, no tg
test_rt_timeout_recorded()              # _rt_work_cmd returns 124 -> RT_LAST "FAILED took longer than 2 hours"; tg message
test_rt_second_run_refused_while_locked()   # hold RT_LOCK -> rt_cli prints "a restore test is already running"
test_rt_alerts_run_starts_it_when_due() # _rt_spawn recorded once; a second alerts_run does not spawn again
```

- [ ] **Step 2: Run, expect FAIL** (`rt_due: command not found`).

- [ ] **Step 3: Implement `restoretest.sh`, the two flags and the `alerts_run` hook**

In `server-manager.sh`:
- add both flags to the `SERVER_MANAGER_UI=plain` list;
- dispatch `--restore-test` to `alerts_load; rt_cli`;
- dispatch `--restore-test-work` to `alerts_load; rt_work`.

- [ ] **Step 4: Run, expect PASS** (`alerts_test.sh` all pass)

- [ ] **Step 5: Commit**

```bash
git add lib/modules/12-alerts/restoretest.sh
git commit -m "feat(alerts): weekly restore test of DB dumps and the server backup" -- lib/modules/12-alerts/restoretest.sh lib/modules/12-alerts/alerts.sh server-manager.sh tests/alerts_test.sh
```

---

### Task 7: Morning report

**Files:**
- Create: `lib/modules/12-alerts/report.sh`
- Modify: `lib/modules/12-alerts/alerts.sh` (`alerts_daily_report` sends the new report; the `dashboard_render` copy is removed)
- Test: `tests/alerts_test.sh`

**Interfaces:**
- Consumes:
  - `al_forecast_text` (Task 4), `al_ct_problem_count` (Task 3), `rt_last` (Task 6);
  - `db_installed`, `db_load`/`DB_SCHEDULE`, `sb_load`/`SB_SCHEDULE`;
  - `$STATE_DIR/db-last-backup` and `$STATE_DIR/server-last-backup`, both in the form `YYYY-MM-DD HH:MM RESULT details`.
- Produces:
  - `al_report_text`: plain text, one line per row, in the spec's order and layout;
  - `alerts_morning_report`: sends `al_report_text | tg_html` with `tg_send`;
  - `alerts_daily_report` keeps its time check and its `daily_sent` marker, and calls `alerts_morning_report`.

**Lines:**
- **Line 1:** `☀️ <hostname> - <date '+%a %d %b'>`.
- **⚠️ lines,** in this order:
  1. Each active problem's text (line 2 of each `$AL_STATE/active/*` file).
  2. Database backup, only when `db_installed` and `DB_SCHEDULE != off`:
     - result FAILED or PARTIAL → `⚠️ Database backup <RESULT> <HH:MM>: <details>. See: Database > Backup now.`;
     - backup date older than 2 days, or no file → `⚠️ Database backup is <n> days old. See: Database > Backup schedule.` For a missing file, use `has not run yet`.
  3. Server backup, only when `SB_SCHEDULE != off`: the same rules, with `See: Server backup.`.
  4. Restore test: `rt_last` FAILED → `⚠️ Restore test FAILED <date>: <details>. See: Alerts > Restore test.`
  5. Updates:
     - `⚠️ <n> security updates waiting. Install: Updates.` only when `secupd` is not already an active key; the count comes from `cached alertsec 21600 security_updates_count`;
     - `⚠️ A reboot is needed to finish updates.` only when `reboot` is not active and `/var/run/reboot-required` exists.
- **The ✅ line:** `✅ All good` when there is no ⚠️ line, else `✅ Nothing else needs you.`
- **`Last 24 h: <a> alerts (<o> still open), <s> SSH login(s), rebooted <r>x`:**
  - read from `tail -n 5000 "$LOG_FILE"`, taking only lines whose first two fields are at or after now − 24 h (compare `YYYY-MM-DD HH:MM:SS` as strings);
  - `s` counts `ALERT sent: SSH login:`;
  - `r` counts `ALERT sent: Server started`;
  - `a` counts the other `ALERT sent:` lines;
  - `o` = `alerts_active_count`.
- **`Backups:`** shown when the Database is installed or `SB_SCHEDULE != off`. Example: `Backups: DB OK 03:00 · Server OK 03:30`. The time is the file's `HH:MM`, prefixed with `DD Mon` when the date is not today.
- **`Restore test:`** shown when `RESTORE_TEST != off`: `Restore test: <RESULT> <date> (<details>)`, or `Restore test: not run yet (<RESTORE_TEST>)`.
- **`Disk:`** one `<mount> <pct>% (<al_forecast_text>)` per mount from `disk_usage_list`, joined by ` · `.
- **`Containers:`** shown when `_dk_have_cmd`:
  - `Containers: <running> running · <al_ct_problem_count> problems`, where running = `docker ps -q | wc -l`;
  - or `Containers: Docker is not running` when `! docker_ready`.
- **`Updates:`** `Updates: <n> security updates waiting`, or `Updates: none waiting`.

- [ ] **Step 1: Failing tests**

```bash
test_report_all_good()                 # nothing set up -> first line starts "☀️ ", has "✅ All good", no "⚠️"
test_report_active_problem_on_top()    # active file "Disk / is 95% full ..." -> line 2 is "⚠️ Disk / is 95% full ..."; has "✅ Nothing else needs you."
test_report_db_backup_failed()         # DB installed, DB_SCHEDULE 03:00, db-last-backup "<today> 03:00 FAILED shop" -> "⚠️ Database backup FAILED 03:00: shop. See: Database > Backup now."
test_report_db_backup_too_old()        # date 3 days ago, OK -> "⚠️ Database backup is 3 days old."
test_report_no_backup_lines_without_db()  # no DB, SB off -> no "Backups:" line
test_report_restore_failed()           # RT_LAST "… FAILED shop - 2 of 3 tables" -> "⚠️ Restore test FAILED"
test_report_updates_not_twice()        # active key secupd + cached count 3 -> exactly one line containing "security updates"... among ⚠️ lines
test_report_last_24h_counts()          # log: 2 ALERT sent (one 30 h old), 1 SSH login, 1 Server started, 1 active -> "Last 24 h: 1 alerts (1 still open), 1 SSH login(s), rebooted 1x"
test_report_without_log_file()         # LOG_FILE missing -> "Last 24 h: 0 alerts (0 still open), 0 SSH login(s), rebooted 0x"
test_report_short()                    # 3 active problems + everything set up -> at most 15 lines
test_daily_report_sends_morning_report()  # DAILY_REPORT=00:00, alerts_run -> tg.log contains "☀️" and not "Daily report -"
```

- [ ] **Step 2: Run, expect FAIL.**

- [ ] **Step 3: Implement `report.sh` and switch `alerts_daily_report`.**

- [ ] **Step 4: Run, expect PASS.**

- [ ] **Step 5: Commit**

```bash
git add lib/modules/12-alerts/report.sh
git commit -m "feat(alerts): short morning report about what needs doing" -- lib/modules/12-alerts/report.sh lib/modules/12-alerts/alerts.sh tests/alerts_test.sh
```

---

### Task 8: Menus, help and UI checks

**Files:**
- Modify: `lib/modules/12-alerts/module.sh` (`alerts_menu`, `alerts_choose`, `alerts_limits`, `alerts_daily`, `alerts_help`, new `alerts_restore_menu`)
- Test: `tests/alerts_test.sh`, `tests/ui_test.sh`

**Interfaces:**
- Consumes: `rt_cli`, `rt_last`, `al_forecast_text`.
- Produces: the user-facing menus.

**Exact items:**
- **`alerts_menu`:**
  - add `restore "Restore test - weekly proof backups restore (now: $RESTORE_TEST)"` after `daily`;
  - change `daily` to `"Daily report - what needs doing, each day (now: ${DAILY_REPORT:-off})"`.
- **`alerts_choose`:**
  - add `A_DOCKER "Containers down, restarting or unhealthy"` and `A_FORECAST "Disk will be full soon (forecast)"` to the list and to the save loop;
  - add a header line: `Checks run only while alerts are ON.`
- **`alerts_limits`:**
  - add `FORECAST_DAYS "Disk forecast - alert when full within $FORECAST_DAYS days"`;
  - its validation: 1-365, with the message `Use a number from 1 to 365`.
- **`alerts_restore_menu`** (title `Restore test`):
  - The header shows:
    - `Last result: <rt_last or "not run yet">`;
    - `Runs only while alerts are ON.`
  - Item `when`: `"When - day and time, or off (now: $RESTORE_TEST)"`.
    - It asks with `ui_input` for `Day HH:MM` (e.g. `Sun 05:00`) or `off`, and validates with the same regex as `alerts_load`.
    - It saves the value, and writes `$AL_STATE/restore_test_at` as now, so the test does not start at once.
  - Item `run`: `"Run now - test the newest backups (can take a while)"`.
    - `run_visible "Restore test" rt_cli`, then `ui_msg` with `rt_last`.
- **`alerts_daily`:** the prompt text describes the short report, not "like Monitor > Overview".
- **`alerts_help`:** add the sections CONTAINERS, DISK FORECAST, RESTORE TEST and MORNING REPORT, with these points:
  - what is watched;
  - the stop-on-purpose rule;
  - 3 days of data before a forecast;
  - `smtest_` databases;
  - the limits of 5 GB, 2 h and 2× + 500 MB;
  - "nothing runs while alerts are OFF".
  - Lines at most 64 characters.

- [ ] **Step 1: Failing tests**

```bash
# tests/alerts_test.sh
test_restore_menu_sets_time()          # ANSWERS: when, "Tue 04:30", <cancel> -> RESTORE_TEST saved "Tue 04:30"; restore_test_at written
test_restore_menu_rejects_bad_time()   # "Sunday" -> MSG with "Day HH:MM"; value unchanged
test_choose_saves_new_ticks()          # checklist answer without A_DOCKER -> A_DOCKER=0 saved
test_limits_forecast_days_range()      # FORECAST_DAYS 400 -> "Use a number from 1 to 365"
# tests/ui_test.sh: extend test_notags_monitor_network_alerts with "Restore test"
```

- [ ] **Step 2: Run, expect FAIL.**

- [ ] **Step 3: Implement.**

- [ ] **Step 4: Run the whole suite**

Run: `tests/run.sh`
Expected:
- every file ends `---- N/N passed`, and the exit code is 0;
- `ui_test.sh` passes, which covers item lengths, help lengths and breadcrumbs;
- `docker_test.sh` 75, `db_test.sh` 78, `alerts_test.sh` all.

- [ ] **Step 5: Commit**

```bash
git commit -m "feat(alerts): menus and help for containers, forecast, restore test, report" -- lib/modules/12-alerts/module.sh tests/alerts_test.sh tests/ui_test.sh
```

---

## Final checks (after Task 8)
- `tests/run.sh` → exit 0.
- `bash -n` on every changed file → no output.
- `grep -rn 'Docker > Service' lib` → no output (the spec's pointer was corrected to `Docker > Start Docker`).
