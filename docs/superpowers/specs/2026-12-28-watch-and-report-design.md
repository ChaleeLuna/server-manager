# Container alerts, disk forecast, restore test, morning report - design (round 3 of 5)

Date: 2026-12-28 · Status: waiting for the owner's review · Branch: `watch-and-report`

## Why
The owner runs one server alone. They found out about the full disk only when installs
failed. They want Telegram to say so **before** something breaks, and they want proof that
the backups can actually be restored. All four parts serve that one goal.

## Decided with the owner
- **Morning report: short, about what needs doing.** One screen on a phone. A `⚠️` line on
  top for each thing that needs action, with the menu to go to. Otherwise `✅ All good`.
  This replaces the current daily report (a copy of Monitor > Overview).
- **Container alerts**, **disk-full forecast** and **weekly restore test** as played back in
  chat and confirmed ("ตรงแล้ว"). The exact rules are below.

## Approaches
- **A. Everything runs inside the existing Alerts check (`--alerts-run`, every 2 minutes).**
  - Container checks run on every pass.
  - The disk sample is taken once a day.
  - The restore test and the morning report run once at their set time, the same way the
    daily report works today (a "sent today/this week" marker).

  *Picked (builder's call, stated to the owner):* one timer, one lock and one Telegram path.
  Problems get the existing start/reminder/resolved handling for free.
- B. Separate systemd timers for the restore test and the report. Turned down: more units
  to create, restore and remove. Everything needs Telegram anyway, which already lives in
  Alerts.
- C. An external monitoring stack (Prometheus, Uptime Kuma ...). Turned down: much more than
  one small server needs, and against the tool's "one bash tool" shape.

**Consequence of A:** nothing in this round runs while Alerts are OFF. The menu says so next to
each new setting.

## What the owner gets

### 1. Container alerts (new tick in Alerts > Choose alerts, ON by default: `A_DOCKER`)
Checked each pass when Docker is installed and running (`docker_ready`). Containers are found with
`docker ps -a` plus `docker inspect` of `.Name`, `.State.Status`, `.State.Restarting`,
`.State.ExitCode`, `.State.OOMKilled`, `.State.Health.Status`, `.RestartCount` and
`.HostConfig.RestartPolicy.Name`.

| Problem | Rule | Message (key) |
|---|---|---|
| Crash loop | `.RestartCount` went up by **3 or more within 10 minutes**, or `.State.Restarting` is true on two passes in a row | `Container <n> keeps restarting (<k> restarts in 10 min). See: Docker > Containers.` (`ct-loop-<n>`) |
| Unhealthy | health status `unhealthy` | `Container <n> is unhealthy (its healthcheck fails). See: Docker > Containers.` (`ct-health-<n>`) |
| Down | **all of:** status `exited` or `dead`; restart policy `always`, `unless-stopped` or `on-failure`; **not stopped on purpose** (below); **and** the exit code is not 0/143/137 **or** `OOMKilled` is true | `Container <n> is down (exit <code>[, out of memory]). See: Docker > Containers.` (`ct-down-<n>`) |
| This tool's own container missing | Database installed but `server-manager-postgres` is absent; Cloudflare connected but `server-manager-cloudflared` is absent | `Container <n> is missing. Start it: Database > Start / Deploy > Cloudflare.` (`ct-down-<n>`) |

- **Stopped on purpose:** Docker > Containers > Stop and Database > Stop write
  `$STATE_DIR/stopped-on-purpose/<name>`. Start, Restart, Database > Start and every deploy of an
  app delete that marker. A container with a marker is never "down". Containers with restart
  policy `no` are never "down" (one-off jobs).
- *(Builder-check call.)* The Down rule is one AND. A clean stop from the shell
  (`docker stop` or `docker compose stop` gives exit 0/143/137) therefore never alerts, even with
  no marker. A crash or an out-of-memory kill of a container that should be running does alert.
  The marker only matters for a container that a menu stopped and that then exits badly.
- *(Builder-check call.)* **Docker not running:** when Docker is installed but `docker_ready` is
  false, no `ct-*` check runs and the open `ct-*` problems are **kept as they are**. They are
  neither resolved nor re-sent. Instead, one problem `docker-down` is raised:
  `Docker is not running - containers are not checked. See: Docker > Service.`. It is raised
  only when something here needs Docker (Database installed, Cloudflare connected, or an app
  deployed). It resolves when Docker answers again. The report's Containers line then reads
  `Containers: Docker is not running`.
- Restart counts are kept in `$AL_STATE/ct-restarts/<name>` as `epoch count` lines covering the
  last 10 minutes.
- They go through `alert_problem`, so the first message, the reminder every `REPEAT_HOURS` and the
  `✅ RESOLVED` work as for every other problem. `_al_check_on` learns `ct-*` → `A_DOCKER`.
- A removed container resolves its alert, because it is no longer seen.

### 2. Disk-full forecast (new tick `A_FORECAST`, ON; new limit `FORECAST_DAYS=14`)
- **Sample:** once a day, on the first pass after midnight, append
  `<YYYY-MM-DD> <mount> <used bytes> <size bytes>` to `$STATE_DIR/disk-history` for each mount
  `disk_usage_list` reports. Keep 30 days.
- **Forecast per mount:**
  - Least-squares slope of used bytes over the last 14 days of samples. At least 3 days are
    needed; until then: "not enough data yet (n days)".
  - Slope ≤ 0, or under 1 MB/day: "not growing".
  - Otherwise `days_left = (size - used) / slope`, shown rounded.
- **Alert** (`disk-forecast-<mount>`) when `days_left < FORECAST_DAYS`:
  `Disk <m> will be full in about <d> days (grows <x>/day). Free space: Disk Manager.`
  It resolves when the forecast goes back above the limit.
- **Shown in:**
  - the morning report;
  - Disk Manager's disk overview as one line per mount: `full in ~41 days at this rate`,
    `not growing` or `forecast after 3 days of data`;
  - Alert limits, which gains `FORECAST_DAYS "Disk forecast - alert when full within N days"`.

### 3. Weekly restore test (new setting `RESTORE_TEST`, default `Sun 05:00`, `off` allowed)
Runs once a week on the first pass at or after that time. It sends nothing when there is nothing
to test. The result goes to `$STATE_DIR/restore-test-last` as `<date> OK|FAILED|SKIPPED <details>`.

- *(Builder-check call.)* **Runs beside the Alerts pass, not inside it.** When the test is due,
  the pass writes the "ran this week" marker and starts the test as a detached child
  (`server-manager --restore-test`, `setsid`/`nohup`). The child has its own lock
  `$STATE_DIR/restore-test.lock` and is wrapped in `timeout 2h`. The 2-minute alerts keep running
  meanwhile. A timeout is recorded as `FAILED (took longer than 2 hours)`. Run now in the menu
  starts the same command, in the foreground, through `run_visible`.
- *(Builder-check call.)* **Size cap:** a dump bigger than 5 GB is `SKIPPED (too big to test
  weekly)`. This keeps one test well inside the 2 hours and the Database lock short.
- *(Builder-check call.)* **The scheduled Database backup must never be skipped because of the
  test.**
  - The test takes the Database lock once per database, not for the whole run. The lock is
    released between databases.
  - `--db-backup` (the scheduled run only) now waits for the lock with `flock -w 3600` instead of
    giving up at once. If it still cannot get the lock, it fails loudly: the usual FAILED result in
    `db-last-backup` and the usual Telegram message, `could not get the Database lock`. A silent
    skip is gone.
  - The menu's Backup now keeps today's behaviour: "another backup is running".

- **Databases** (when PostgreSQL is installed and healthy), for the newest local dump of each
  database in `$DB_BACKUP_DIR`:
  1. Hold the Database lock (`flock -w 600` on `db-backup.lock`, the same as the Server backup).
  2. **Free disk check:** free space on the Docker data root must be at least 2× the dump's size
     plus 500 MB. Otherwise that database is `SKIPPED (not enough free disk)`.
  3. Restore it into `smtest_<db>` (`createdb` + `pg_restore --no-owner --no-privileges`).
  4. **Check:** the number of tables in the dump (`pg_restore --list`, TABLE entries) equals the
     number of tables in `smtest_<db>`; when the dump has tables, at least one has rows.
  5. Always `DROP DATABASE smtest_<db>`, also on failure. A leftover `smtest_*` from an earlier
     crashed run is dropped first.
- **Server backup** (when a key and a local backup exist): open the newest local file with
  `sb_open` into a 700 temp folder, check every part in `PARTS` exists, then delete the folder.
  No restore is made.
- **Result:**
  - All passed → no message at the time; the report shows it.
  - Any failure → `❌` Telegram message right away (`alert_event`):
    `Restore test FAILED: <what> - <why>. The backups may not be usable.`
  - Skipped parts are not failures, but the report lists them.
- **Setting:** Alerts gains `restore "Restore test - weekly check that backups restore (now:
  Sun 05:00)"`, which asks for a day (Mon-Sun) and a time, or off. The same screen has
  `Run now`.

### 4. Morning report (replaces the daily report; same setting `DAILY_REPORT`, default 08:00)
HTML for Telegram, about 8-15 lines, built by `alerts_morning_report`:

```
☀️ web-01 - Mon 29 Dec
⚠️ Disk / will be full in about 9 days. Free space: Disk Manager.
⚠️ Server backup FAILED 03:30: Drive: could not copy ... See: Server backup.
✅ Nothing else needs you.            (or "✅ All good" when there is no ⚠️ line)
Last 24 h: 2 alerts (1 still open), 1 SSH login, rebooted 0x
Backups: DB OK 03:00 · Server OK 03:30
Restore test: OK Sun 05:00 (2 databases, server backup)
Disk: / 62% (full in ~41 days) · /data 12% (not growing)
Containers: 6 running · 0 problems
Updates: 3 security updates waiting
```

**⚠️ lines, in this order, each with where to go:**
- every active problem in `$AL_STATE/active` (its text already names the menu);
- a backup whose last result is FAILED/PARTIAL or older than 2 days while its schedule is on;
- a FAILED restore test;
- security updates waiting or a reboot needed.

**The other lines:**
- *Last 24 h* counts `ALERT sent` / `ALERT resolved` lines in `$LOG_FILE` from the last 24 hours,
  plus SSH logins and reboots from the same lines.
- *Backups*, *Restore test* and *Containers* lines appear only when that thing is set up
  (installed, or scheduled), so a server without a Database does not get a "DB: never" line.

The old dashboard copy is dropped. The Daily report menu item keeps its place and its time.

## Constraints
- **Code rules:** bash only, no python, no new packages. `docker`/`jq` are used only where they
  are already used, and container data comes from `docker inspect -f` formats, not jq.
- **UI rules:** `UI_NOTAGS=1` menus, items at most 62 characters, help lines at most 64, English
  UI, breadcrumbs that name real items.
- **Speed:** the 2-minute pass must stay fast. Container checks use one `docker ps -a -q` and one
  `docker inspect` for all containers. The restore test is the only slow part. It runs weekly as
  its own process (above), so it never holds up the pass.
- **The restore test never touches a real database:** it only creates and drops `smtest_*`
  names, and refuses any other name.
- **New settings** go into `alerts.conf` through `AL_KEYS` with validation in `alerts_load`
  (`A_DOCKER`, `A_FORECAST`, `FORECAST_DAYS` 1-365, `RESTORE_TEST` `off` or `Day HH:MM`).
- **Tests:** unit tests with stubs in the Docker test image (extend `tests/` the way the other
  suites do). No test starts or stops real containers on the developer's machine.

## Non-goals
- Per-container CPU/RAM alerts (round 4 brings resource limits).
- Forecasting RAM or anything other than disk.
- Restoring the Server backup for real in the test.
- Report delivery other than Telegram.

## Anti-goals
- **Alert noise:**
  - an alert for a container the owner stopped on purpose;
  - a forecast alert from 1-2 days of data;
  - a restore-test message every week when all is well.
- A restore test that can fill the disk or lock the Database for long.
- A morning report the owner has to scroll.

## Left to the builder
- File layout inside `12-alerts/`, with new files allowed, e.g. `containers.sh`, `forecast.sh`,
  `restoretest.sh` and `report.sh`.
- The exact wording of the non-⚠️ lines, and the help text.
- How the Disk Manager line is drawn.
- The bytes helper for the forecast; the order of the `_al_check_on` cases, so that
  `disk-forecast-*` maps to `A_FORECAST` and not to `A_DISK`; the form of the weekly marker; and
  removing duplicate ⚠️ lines from the report (e.g. a backup problem that is also an active alert).
