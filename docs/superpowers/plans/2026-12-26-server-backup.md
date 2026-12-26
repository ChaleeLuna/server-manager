# Server backup and restore Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Server backup menu that packs this tool's settings, users, system tuning, firewall and
database dumps into one gpg-encrypted file on Google Drive. It can rebuild a fresh server from that file.

**Architecture:** New module `lib/modules/48-backup/` (prefix `sb_`):
- *collect* writes each part into a work folder;
- *backup* tars, encrypts, keeps and uploads the result;
- *open* decrypts and checks a file;
- *restore* applies each part through the tool's existing functions;
- *menu* ties these together.

Every system path is read and written as `"$SB_ROOT/<path>"`, with `SB_ROOT` empty in real use. Tests point it at a temp folder and stub the commands that change the system.

**Tech Stack:** bash 4+, tar + gzip, gpg (`gnupg`), rclone through `db_rclone`, existing Database/Users/Swap/SSH/Alerts helpers.

**Spec:** `docs/superpowers/specs/2026-12-26-server-backup-design.md`

## Global Constraints

- **Menus:** `UI_NOTAGS=1`, items "Item - text" of at most 62 characters (a live `$var` counts as 8), help lines at most 64, English UI. The breadcrumbs must name real items.
- **Backup key:** 32 characters from `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`, shown in groups of 4 joined by `-`.
  - Stored in `$CONF_DIR/backup.key`, mode 600, as 32 characters with no dashes.
  - Input is normalized: upper case, spaces and dashes removed.
  - The key never goes on a command line, into `log`, into Telegram, or into the backup.
- **Encryption:** `gpg --batch --yes --pinentry-mode loopback --symmetric --cipher-algo AES256 --passphrase-fd 3`, with the key given on fd 3.
- **File name:** `server-<hostname>-<YYYY-MM-DD_HHMM>.tar.gz.gpg`.
  - Local folder `/var/backups/server-manager/server` (700).
  - Drive folder `server-manager/<hostname>/server`.
  - Keep 3 local and 14 on Drive, each editable 1-99.
- **Settings:** `$CONF_DIR/backup.conf` holds `SB_SCHEDULE` (`off` or `HH:MM`), `SB_KEEP_LOCAL` and `SB_KEEP_DRIVE`. Last result goes in `$STATE_DIR/server-last-backup`.
- **Timer:** unit `server-manager-server-backup` (cron fallback `/etc/cron.d/server-manager-server-backup`), which runs `server-manager.sh --server-backup` with no screen.
- **Secrets and safety:**
  - Files that hold secrets are mode 600, folders 700. The work and temp folders are removed on every exit path.
  - Restore never deletes anything, and never changes the password of a user that already exists.
- **Tests:**
  - `tests/backup_test.sh` uses stubs and runs in the test image.
  - `tests/e2e_backup.sh` makes a real backup and restore inside a throw-away `docker run --rm` container, never on the developer's machine.
  - `tests/run.sh` (all suites) must exit 0.
- **Commits:** commit by path. Messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **Wrong key or damaged/truncated file.** The user sees "wrong key or damaged file", nothing is applied, and no temp folder is left (Task 3, `test_open_wrong_key`, `test_open_truncated`).
2. **Restore run as root on a fresh cloud server where no restored user has both sudo and an SSH key.** The SSH drop-ins for root login off and password off are skipped with a reason, so the owner keeps access (Task 5, `test_ssh_guard_skips_lockout`).
3. **The backup's DenyUsers lists the user running the restore, e.g. `ubuntu`.** That user is never written into DenyUsers (Task 5, `test_denyusers_spares_current_user`).
4. **PostgreSQL is stopped when a scheduled backup runs.** The backup is still made, without `db/`, with result `PARTIAL` and a Telegram FAILED message (Task 2, `test_backup_partial_without_db`).
5. **Timer run before anyone opened the menu (no key yet).** It fails with "no backup key yet - open Server backup once" and writes nothing (Task 2, `test_timer_without_key_fails`).

---

### Task 1: Settings, key and the collected parts

**Files:**
- Create `lib/modules/48-backup/config.sh` and `lib/modules/48-backup/collect.sh`.
- Create the test file `tests/backup_test.sh`.
- Modify `tests/Dockerfile` to add `gnupg sudo` to the apt line.

**Interfaces:**
- Produces:
  - Variables: `SB_ROOT` (default empty), `SB_DIR` (`/var/backups/server-manager/server`), `SB_CONF` (`$CONF_DIR/backup.conf`), `SB_KEY` (`$CONF_DIR/backup.key`), `SB_UNIT`, `SB_CRON`, `SB_FORMAT=1`.
  - Settings: `sb_load`, `sb_save` (only known keys with valid values, mode 600).
  - Key: `sb_key_new` writes a new key and prints it. `sb_key_have` returns 0 or 1. `sb_key_show` prints the key in groups of 4. `sb_key_norm <text>` prints the normalized key.
  - `sb_collect <workdir>` fills `<workdir>` with the parts below and writes `<workdir>/manifest`. It sets `SB_DB_NOTE` (empty, or the reason `db/` is missing).
- Consumes: `db_installed`, `db_state`, `db_list_dbs`, `db_backup_one` (run in a subshell with `DB_BACKUP_DIR=<workdir>/db`), `DB_CT`, `alerts_enabled`, `VERSION`, `OPT_DIR`, `STATE_DIR`.

**What `sb_collect` writes:**

| Path | Content |
|---|---|
| `manifest` | `key=value` lines: `SB_FORMAT`, `TOOL_VERSION`, `HOST`, `DATE` (`YYYY-MM-DD HH:MM`), `OS_ID`, `OS_VERSION` (from `$SB_ROOT/etc/os-release`), `PARTS` (space-separated, only parts present), `ALERTS` (`on`/`off`) |
| `tool/` | `cp -a` of `$CONF_DIR` except `backup.key` |
| `state/deploy-history.log` | only if it exists |
| `users/users.txt` | one line per user with UID 1000-59999, except `gh-runner` and `nobody`. Format: `name|shell|gecos|hash|group,group`. The hash comes from `$SB_ROOT/etc/shadow`; the groups are supplementary groups from `id -nG` minus the user's own group. |
| `users/keys/<name>` | the user's `authorized_keys`, only if it exists |
| `users/sudo/<file>` | `$SB_ROOT/etc/sudoers.d/server-manager-*`, except `server-manager-deploy` |
| `users/groups.txt` | `name|member,member`, for groups with GID 1000-59999 that are not a user's own group |
| `system/settings.txt` | `TZ=` (from `timedatectl show -p Timezone --value`); `SWAP_MB=` (only when `$SB_ROOT/swapfile` is active in `/proc/swaps`) |
| `system/files/<abs path>` | each existing file from the spec's `system/` list, under `$SB_ROOT` |
| `firewall/` | `user.rules`, `user6.rules`, `ufw.conf` from `$SB_ROOT/etc/ufw/`, and `$SB_ROOT/etc/default/ufw` as `default-ufw`, only if ufw is installed. **Ruling:** these are ufw's own rule files, not a replay of `ufw show added`, because replaying quoted comments through the shell needs `eval`. |
| `db/<name>.dump`, `db/_roles.sql` | only when `db_installed` and `db_state` is `healthy`; otherwise `SB_DB_NOTE="PostgreSQL not running"` (or empty when PostgreSQL is not installed) |

- [ ] **Step 1: Write the failing tests** in `tests/backup_test.sh`. Copy the `setup_env` from `tests/db_test.sh` and also:
  - set `SB_ROOT=$T/root`;
  - source `lib/modules/48-backup/*.sh`, `20-users/*.sh`, `70-ram/swap.sh` and `12-alerts/*.sh`;
  - stub `getent`, `id`, `timedatectl`, `ufw`, `systemctl`, `sshd`, `visudo`, `useradd`, `groupadd`, `usermod`, `gpasswd`, `chpasswd` and `hostnamectl`. Each stub logs to `$T/cmd.log`.

  The tests:
  - `test_key_new_format`: the key is 32 characters, all from the alphabet; the file has mode 600; `sb_key_show` matches `^([A-Z2-9]{4}-){7}[A-Z2-9]{4}$`.
  - `test_key_norm`: `sb_key_norm " k7qm-ab cd "` prints `K7QMABCD`.
  - `test_settings_defaults_and_bad_values`:
    - with no file: `off`, `3` and `14`;
    - a file with `SB_KEEP_LOCAL=0`, `SB_SCHEDULE=25:00` and `EVIL=1` still gives the defaults;
    - after `sb_save` the file has mode 600.
  - `test_collect_tool_without_key`: `$CONF_DIR/alerts.conf` and `$CONF_DIR/backup.key` exist. After `sb_collect`, `tool/alerts.conf` exists and `tool/backup.key` does not.
  - `test_collect_users`: a fake `getent passwd` and `$SB_ROOT/etc/shadow` hold `alice` (1000), `gh-runner` (999) and `bob` (1001), with keys for alice only. Expect:
    - `users.txt` has a line `alice|/bin/bash|Alice|$6$hash|sudo,docker`;
    - there are no `gh-runner` and no `nobody` lines;
    - `keys/alice` exists and `keys/bob` doesn't;
    - `sudo/server-manager-alice` is copied and `server-manager-deploy` is not.
  - `test_collect_system_files`: `$SB_ROOT/etc/sysctl.d/90-server-manager-bbr.conf` and `$SB_ROOT/etc/ssh/sshd_config.d/00-server-manager-port.conf` exist. Both end up under `system/files/etc/...`, and `settings.txt` has `TZ=Asia/Bangkok`.
  - `test_collect_manifest_parts`: with no PostgreSQL and no ufw, `PARTS` is exactly `tool users system`, and `HOST` and `TOOL_VERSION` are set.
  - `test_collect_db_note_when_stopped`: `db_installed` is true and `db_state` prints `exited`. There is no `db/`, and `SB_DB_NOTE` is `PostgreSQL not running`.
- [ ] **Step 2: Run** `docker build -q -t server-manager-test tests && docker run --rm -v "$PWD:/src:ro" server-manager-test bash /src/tests/backup_test.sh`. Expected: every test FAILs because the functions are missing.
- [ ] **Step 3: Implement** `config.sh` and `collect.sh` as specified in the Interfaces block. Generate the key with `LC_ALL=C tr -dc <alphabet> </dev/urandom | head -c 32` and write it with `umask 077`.
- [ ] **Step 4: Run** the same command. Expected: all PASS. Then run `tests/run.sh`. Expected: rc 0.
- [ ] **Step 5: Commit** with `git add -- lib/modules/48-backup tests/backup_test.sh tests/Dockerfile` and the message `feat(backup): key, settings, collect the parts`.

### Task 2: Backup run, keep/trim, Drive, schedule, CLI

**Files:**
- Create `lib/modules/48-backup/backup.sh`.
- Modify `server-manager.sh`: add `--server-backup` to the plain-UI line and to the dispatch, and add it to the usage comment.
- Test: `tests/backup_test.sh`.

**Interfaces:**
- Produces:
  - `sb_backup_run`: lock on `$STATE_DIR/server-backup.lock`, using the `flock 9` pattern of `db_with_lock`. It returns 0 for OK, 1 for FAILED or PARTIAL, and 2 when another run holds the lock.
  - It writes `$STATE_DIR/server-last-backup` as `<YYYY-MM-DD HH:MM> OK|PARTIAL|FAILED <details>`, and prints that line when `SB_QUIET` is set.
  - `sb_file_name` prints the file name for now.
  - `sb_local_list` prints local backups, newest first.
  - `sb_drive_dir` prints `server-manager/$(hostname)/server`.
  - `sb_drive_list [host]` prints that host's Drive files, newest first.
  - `sb_drive_hosts` lists the folders under `server-manager/` that contain `server/`.
  - `sb_schedule_set off|HH:MM` follows the shape of `db_schedule_set`.
  - `sb_backup_cli` sets `SB_QUIET=1`, then calls `sb_load` and `sb_backup_run`.
- Consumes:
  - `sb_collect`, `sb_key_have` and `SB_DB_NOTE` (Task 1);
  - `db_rclone`, `db_drive_ready` and `db_notify`.
  - Upload and size-check the same way `db_drive_upload` does, but into `sb_drive_dir`. Trim with `deletefile --drive-use-trash=false` on names matching `^server-.+-[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{4}\.tar\.gz\.gpg$`.

**Order inside `sb_backup_run`:**
1. If `sb_key_have` fails, fail with `no backup key yet - open Server backup once`.
2. Check free disk (at least 2× the last backup's size, or 50 MB).
3. Create the work folder `mktemp -d "$SB_DIR/.work.XXXXXX"` and remove it with a `trap ... RETURN`.
4. Run `sb_collect`.
5. `tar -czf - -C work .`, piped into gpg, written to `name.part`, then `mv` to the final name, mode 600.
6. Trim local copies to `SB_KEEP_LOCAL`.
7. If Drive is ready, upload and trim to `SB_KEEP_DRIVE`.
8. Write the result:
   - `OK <size>, Drive OK|not connected|FAILED: why`;
   - `PARTIAL: no database dump (<SB_DB_NOTE>) ...` when `SB_DB_NOTE` is set.

   Then call `db_notify ok|fail` and `log`.

- [ ] **Step 1: Write the failing tests:**
  - `test_backup_makes_encrypted_file`:
    - The run returns 0 and makes exactly one `server-*.tar.gz.gpg` in `SB_DIR`, with mode 600.
    - `gpg --batch --pinentry-mode loopback --passphrase-fd 3 -d ... 3<"$SB_KEY" | tar -tzf -` lists `./manifest`.
    - No `.work.*` or `.part` file is left.
    - The key text does not appear in `$LOG_FILE` or `$T/tg.log`.
  - `test_backup_trims_local`: with `SB_KEEP_LOCAL=3`, five existing dated files plus one new run leave the newest three.
  - `test_backup_uploads_and_trims_drive`:
    - `db_drive_ready` is true, and the rclone stub answers `lsf --format sp` with the right size;
    - `rclone.log` has `copy ... gdrive:server-manager/<host>/server`;
    - with 16 listed files, it has 3 `deletefile` calls (14 + new kept), naming the oldest.
  - `test_backup_drive_not_connected_still_ok`: the result line contains `OK` and `Drive: not connected`.
  - `test_backup_partial_without_db`: with `SB_DB_NOTE` set by a stopped DB, the run returns 1, the file is still made, the last line contains `PARTIAL: no database dump (PostgreSQL not running)`, and `tg.log` has a `❌` line.
  - `test_timer_without_key_fails`: with no key, `sb_backup_cli` returns 1, nothing is in `SB_DIR`, and the output contains `no backup key yet - open Server backup once`.
  - `test_schedule_writes_timer`:
    - `sb_schedule_set 03:30` (with a `has_systemd` stub true and units under `$T/units`) writes a `.timer` with `OnCalendar=*-*-* 03:30:00`, a `.service` with `--server-backup`, and saves `SB_SCHEDULE=03:30`;
    - `sb_schedule_set off` removes both files;
    - `sb_schedule_set 3:3` returns 1.
- [ ] **Step 2: Run** `docker run --rm -v "$PWD:/src:ro" server-manager-test bash /src/tests/backup_test.sh`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement** `backup.sh` and the CLI lines (`SB_UNIT_DIR=/etc/systemd/system`, overridable).
- [ ] **Step 4: Run** the same command, then `tests/run.sh`. Expected: all PASS, rc 0.
- [ ] **Step 5: Commit** with the message `feat(backup): encrypted backup, keep and Drive copies, schedule`.

### Task 3: Open a backup (decrypt, check, find on Drive)

**Files:**
- Create `lib/modules/48-backup/open.sh`.
- Test: `tests/backup_test.sh`.

**Interfaces:**
- Produces:
  - `sb_open <file> <key> <dir>`: decrypts and untars into `<dir>`, which the caller creates with mode 700. It returns 0, or 1 with `SB_REASON` set to one of:
    - `wrong key or damaged file`;
    - `not a server backup` (no manifest, or `SB_FORMAT` is not 1);
    - `made by a newer version (<v>) - run Updates first`.
  - `sb_manifest <dir> <KEY>` prints one value from the manifest.
  - `sb_os_differs <dir>` returns 0 when the OS id or version differs from this server's.
  - `sb_drive_get <host> <file> <dest>` downloads a file and returns 0 when it arrived non-empty.
- Consumes: `VERSION`. Compare versions with `sort -V`.

- [ ] **Step 1: Write the failing tests.** Make a real backup with Task 2, then:
  - `test_open_roundtrip`: the right key, given with dashes and in lower case, works. The manifest's `HOST` is readable and `tool/alerts.conf` is back.
  - `test_open_wrong_key`: returns 1 with `SB_REASON` = `wrong key or damaged file`, and `<dir>` is empty afterwards.
  - `test_open_truncated`: a file cut to half its size fails the same way.
  - `test_open_newer_version_refused`: the manifest has `TOOL_VERSION=99.0.0`, and the reason contains `run Updates first`.
  - `test_os_differs`: compare `OS_VERSION=22.04` with `$SB_ROOT/etc/os-release` `VERSION_ID="24.04"`.
- [ ] **Step 2: Run** the test file. Expected: the new tests FAIL.
- [ ] **Step 3: Implement** `open.sh`. On any failure, empty `<dir>` with `find <dir> -mindepth 1 -delete`.
- [ ] **Step 4: Run** the test file and `tests/run.sh`. Expected: PASS, rc 0.
- [ ] **Step 5: Commit** with the message `feat(backup): open and check a backup`.

### Task 4: Restore tool settings and hostname

**Files:**
- Create `lib/modules/48-backup/restore.sh`.
- Test: `tests/backup_test.sh`.

**Interfaces:**
- Every `sb_restore_<part> <dir>` prints lines `ok      <what>`, `skipped <what> - <why>` or `FAILED  <what> - <why>`. It returns 0 unless something FAILED, and it never stops on a failure.
- Produces:
  - `sb_server_in_use`: returns 0 when `$CONF_DIR` holds files other than `rclone.conf`, `backup.key` and `backup.conf`, or when `$DB_DATA` is not empty.
  - `sb_save_current`: writes `/var/backups/server-manager/before-restore-<stamp>.tar.gz` (600) and prints its path.
  - `sb_restore_hostname <dir> yes|no`:
    - `yes` sets the old name the way `hostname_change` does (hostnamectl, `/etc/hosts` line 127.0.1.1, the cloud-init preserve file), but without its UI. Move that core into `hostname_set <name>` in `85-system/system.sh`, and have `hostname_change` call it.
    - `no` remembers the new name for the next step.
  - `sb_restore_tool <dir> <key> <with_db 0|1>`:
    - copies `tool/` into `$CONF_DIR` with folders 700 and files 600;
    - keeps the current `rclone.conf` when `db_drive_ready` is already true;
    - writes `backup.key` from `<key>`;
    - leaves out `postgres/` when `with_db` is 0;
    - copies `state/deploy-history.log` back;
    - when the hostname was not taken, rewrites `DB_DRIVE_DIR=server-manager/<old>/` to the new host in `postgres/settings.conf`;
    - then re-creates the timers: `alerts_enable` when the manifest says `ALERTS=on`, `db_schedule_set` with the restored `DB_SCHEDULE` (only when `with_db` is 1), and `sb_schedule_set` with the restored `SB_SCHEDULE`.

- [ ] **Step 1: Write the failing tests:**
  - `test_in_use_detection`: an empty `CONF_DIR` gives 1, one with only `rclone.conf` gives 1, and one with `alerts.conf` gives 0.
  - `test_restore_tool_modes_and_key`: afterwards `alerts.conf` has mode 600, `apps/web/` has mode 700, and `backup.key` holds the typed key.
  - `test_restore_tool_keeps_working_drive`: the current `rclone.conf` says `NEW`, the backup's says `OLD`, and `db_drive_ready` is true. The file still says `NEW`.
  - `test_restore_tool_without_db_skips_postgres`: with `with_db` 0, no `$CONF_DIR/postgres`, and no `db_schedule_set` call (spy).
  - `test_restore_tool_rewrites_drive_dir`: after the hostname answer `no`, with old `oldbox` and new `newbox`, `settings.conf` has `DB_DRIVE_DIR=server-manager/newbox/postgres`.
  - `test_restore_tool_recreates_timers`: with `ALERTS=on` and `SB_SCHEDULE=03:30`, `alerts_enable` and `sb_schedule_set 03:30` are called (spies).
  - `test_hostname_set`: `hostname_set oldbox` calls `hostnamectl set-hostname oldbox` and writes `127.0.1.1	oldbox` into `$SB_ROOT/etc/hosts`.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** Make `hostname_set` use `$SB_ROOT` for `/etc/hosts` and the cloud-init file. Keep `hostname_change` behaving the same.
- [ ] **Step 4: Run** `backup_test.sh` and `tests/run.sh`. Expected: PASS, rc 0.
- [ ] **Step 5: Commit** with the message `feat(backup): restore settings and hostname`.

### Task 5: Restore users, system settings (SSH guard) and firewall

**Files:**
- Modify `lib/modules/48-backup/restore.sh`.
- Test: `tests/backup_test.sh`.

**Interfaces:**
- Produces `sb_restore_users <dir>`, `sb_restore_system <dir>` and `sb_restore_firewall <dir>`, in the line format of Task 4.
- `sb_restore_system` also sets `SB_HELD_DAEMON_JSON` (a path) when Docker is not installed yet.
- `SB_ASK_PORT` is a function name (default `ui_yesno`), so tests can answer the SSH port question.
- Consumes: `swap_create`, `ssh_reload`, `ssh_ports`, `ADMIN`, `SUDO_USER`, and `auth_keys_file`.

**Rules:**
- **Users:**
  - Create missing groups first.
  - Create a missing user with `useradd -m -s <shell> -c <gecos> -G <groups that exist> <name>`, then set the password with `chpasswd -e` on stdin. **Ruling:** not `usermod -p`, because it puts the hash on the command line.
  - For a user who already exists: do not touch the password; append only the key lines its `authorized_keys` lacks (`~/.ssh` 700, file 600, owned by the user).
  - Copy a sudo file only after `visudo -cf <file>` passes, mode 0440.
  - Add group members that are missing.
- **System:**
  - Time zone: `timedatectl set-timezone`.
  - Swap: `swap_create <MB>` only when `/proc/swaps` has no entry.
  - Copy each non-SSH file, then run `sysctl --system`, `systemctl daemon-reload` and `systemctl restart systemd-journald`.
  - fail2ban jail present: install fail2ban with apt if it's missing, then `systemctl reload fail2ban`.
  - `/etc/docker/daemon.json`: copy it now if `docker` exists; otherwise hold it.
- **SSH drop-ins:** copy each one to its place, run `sshd -t`, and put it back out if that fails. Each check is skipped with a reason:
  - port: needs a yes from `SB_ASK_PORT`, with text that contains `lets port N in, or you will be locked out`;
  - `01-...-root.conf` and `02-...-auth.conf`: need at least one non-root user who has sudo (in group `sudo`, `admin` or `wheel`, or has a `sudoers.d/server-manager-<user>` file) and a non-empty `authorized_keys`;
  - `99-...-deny.conf`: rewrite it without `${SUDO_USER:-$ADMIN}` and without any name the backup's `users.txt` doesn't have.

  After all of them, run `ssh_reload` once.
- **Firewall:**
  - Install ufw with apt if it's missing.
  - Copy the four files back.
  - Run `ufw allow <p>/tcp` for every port from `ssh_ports`.
  - If the restored `ufw.conf` has `ENABLED=yes`, run `ufw --force enable`; otherwise `ufw reload`.

- [ ] **Step 1: Write the failing tests:**
  - `test_restore_users_creates_missing`:
    - `cmd.log` has `useradd -m -s /bin/bash -c Alice -G sudo alice`;
    - `chpasswd -e` received `alice:$6$hash` on stdin (the stub writes stdin to `$T/chpasswd.in`);
    - no `$6$` appears in `cmd.log`.
  - `test_restore_users_existing_keeps_password_adds_keys`: `getent` already knows bob, whose `authorized_keys` has key A while the backup has A and B. The file ends with A then B (A once), and there's no `chpasswd` call for bob.
  - `test_restore_sudo_needs_visudo`: when the visudo stub fails for one file, that file is not copied, and its line has `FAILED  sudo server-manager-x`.
  - `test_ssh_guard_skips_lockout`:
    - With no sudo user that has a key, `01-` and `02-` are not copied and both lines start with `skipped`.
    - With alice in `sudo` and having a key, both are copied.
  - `test_ssh_port_needs_yes`: answering `no` doesn't copy `00-...-port.conf`; answering `yes` copies it, and the question text has `or you will be locked out`.
  - `test_ssh_bad_dropin_removed`: when the `sshd -t` stub fails for a drop-in, the file is not left in place.
  - `test_denyusers_spares_current_user`: the backup's deny file has `DenyUsers ubuntu mallory`, users.txt has `mallory`, and `SUDO_USER=ubuntu`. The result is `DenyUsers mallory`.
  - `test_restore_system_holds_daemon_json`: with no docker command, `$SB_ROOT/etc/docker/daemon.json` is not written and `SB_HELD_DAEMON_JSON` is set.
  - `test_restore_firewall_allows_ssh_first`: `cmd.log` shows `ufw allow 2222/tcp` (from a stub `ssh_ports`) before `ufw --force enable`.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `backup_test.sh` and `tests/run.sh`. Expected: PASS, rc 0.
- [ ] **Step 5: Commit** with the message `feat(backup): restore users, system settings and firewall`.

### Task 6: Restore databases, tunnel, the to-do list

**Files:**
- Modify `lib/modules/48-backup/restore.sh`.
- Test: `tests/backup_test.sh`.

**Interfaces:**
- Produces:
  - `sb_restore_db <dir>` installs Docker (`docker_install "Restore" "Server backup > Restore"`) when `_dk_have_cmd` fails, writes any held `daemon.json` and restarts Docker. Then:
    - With restored `postgres/` settings: create `$DB_NET` if it's missing; if `DB_PORT` is taken, set `DB_PORT=$(db_free_port)`, rewrite the compose with `db_compose_text`, and save. Then `db_compose up -d` and `db_wait_healthy`.
    - Without them: `db_install`.
    - Then feed `_roles.sql` to `docker exec -i $DB_CT psql -U postgres -q` (errors ignored, with an `ok roles` line), and run `db_restore <dir>/db/<name>.dump <name>` for each dump.
  - `sb_restore_tunnel` installs Docker and writes the held `daemon.json` in the same way when needed, then runs `dp_cfd_compose up -d`. It's skipped unless `dp_cf_ready` is true and `$DP_CFD_DIR/compose.yml` exists.
  - `sb_todo_text <dir> <results>` prints the "What's left" screen and saves it to `$STATE_DIR/restore-todo.txt`. It lists:
    - Tailscale (only if an app has `APP_MODE=private`);
    - one runner line per app in `$DP_APPS_DIR`;
    - the Docker volumes note;
    - every `FAILED` line from `<results>`;
    - the line about turning off the old server.

- [ ] **Step 1: Write the failing tests:**
  - `test_restore_db_uses_restored_settings`: restored `postgres/compose.yml` and `postgres.env` exist and the docker stub is healthy. The docker log has `compose ... up -d`, a `psql -U postgres` with the roles on stdin, and `db_restore` (spy) is called with `shop.dump shop`.
  - `test_restore_db_fresh_without_settings`: `db_install` (spy) is called.
  - `test_restore_db_writes_held_daemon_json`: once `SB_HELD_DAEMON_JSON` is set and docker is installed by the stubbed `docker_install`, `daemon.json` is written before `compose up`.
  - `test_tunnel_skipped_when_not_connected`: gives a `skipped` line.
  - `test_todo_lists_runners_and_failures`: with apps `web` (private) and `api` and one `FAILED  firewall - x` result, the text has the Tailscale line, two runner lines, the FAILED line and `Turn the old server off`.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `backup_test.sh` and `tests/run.sh`. Expected: PASS, rc 0.
- [ ] **Step 5: Commit** with the message `feat(backup): restore databases and tunnel, what is left`.

### Task 7: The menu, the restore flow, help, e2e

**Files:**
- Create `lib/modules/48-backup/menu.sh`, `lib/modules/48-backup/help.sh` and `lib/modules/48-backup/module.sh`.
- Create `tests/e2e_backup.sh`.
- Modify `tests/ui_test.sh`.

**Interfaces:**
- Produces:
  - `sb_menu`, registered as `register_module "Server backup" "settings, users, firewall, DB to Drive" sb_menu`.
  - `sb_restore_flow`.
  - `sb_key_first_time`, which shows the key and needs a yes to `I wrote the key down somewhere that is not this server` before it saves anything. With `no`, the key is deleted again.
  - `sb_help`.
- Consumes: Tasks 1-6, `db_drive_connect`, `db_drive_ready`, `ui_password` and `ui_checklist`.

**The menu:** `UI_NOTAGS=1 ui_menu "Server backup"`.
- Header:
  - `Last backup: <server-last-backup or never>`;
  - `Key: made | not made yet`;
  - `Google Drive: connected | not connected - backups stay on this server only`.
- Items:
  - `backup   "Backup now - settings, users, firewall, database -> Drive"`
  - `schedule "Schedule - now: $SB_SCHEDULE"`: asks `off` or `HH:MM`, then keep-local and keep-Drive.
  - `list     "Backups - list what is on Drive and on this server"`
  - `restore  "Restore - rebuild this server from a backup"`
  - `key      "Backup key - show the key again"`: shown after a yes/no.
  - `drive    "Google Drive - connect the same link Database uses"`
  - `help     "Help - what is saved, the key, restoring a server"`
- Backup now and Schedule call `sb_key_first_time` when there is no key yet.

**`sb_restore_flow`, in order:**
1. **Source:** a menu with `drive "From Google Drive"` and `file "A file on this server"`.
   - For Drive, connect first when needed, then pick a host from `sb_drive_hosts` and a file from `sb_drive_list`.
   - For a file, use `ui_input` with the path.
2. **Key:** `ui_password` for the key, repeated after a wrong key until Cancel.
3. **Summary:** a `ui_yesno` that shows old host, date, version and OS (plus the OS warning when they differ).
4. **Server in use:** when `sb_server_in_use`, ask `ui_input` "Type yes to replace this server's settings", then call `sb_save_current`.
5. **Hostname:** the question, when the names differ.
6. **Parts:** the checklist from the spec, with tags `tool users system firewall db tunnel`; only parts present are shown, all ON.
7. **Apply:** run in the spec's order, collect the lines, show them with `ui_text "Restore"`, then `sb_todo_text | ui_text "What's left"`.

The temp folder is `mktemp -d` (700) and is removed by `trap ... RETURN`.

- [ ] **Step 1: Write the failing tests:**
  - In `ui_test.sh`, `test_notags_backup` asserts that menu.sh has the title `"Server backup"`.
  - The existing item-length, breadcrumb and help-width checks pick up the new files on their own. Check that they scan `lib/modules/*/`; if they don't, add `48-backup`.
  - In `backup_test.sh`:
    - `test_first_key_needs_yes`: with answer `no`, no key file is left.
    - `test_restore_flow_order`: driven by answers (file path, key, yes, all parts) with every `sb_restore_*` as spies, the calls are in the order `tool users system firewall db tunnel`.
    - `test_restore_flow_used_server_needs_yes`: with `sb_server_in_use` true and the answer `no`, no `sb_restore_*` is called.
- [ ] **Step 2: Run** `tests/run.sh`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement** the menu, flow, help (64-character lines, covering what is saved, the key warning, the restore steps and what is not saved) and module.sh.
- [ ] **Step 4: Write `tests/e2e_backup.sh`.** It runs inside `docker run --rm -v "$PWD:/src:ro" server-manager-test bash /src/tests/e2e_backup.sh`, uses real `useradd`/`gpg`/`tar`/`visudo`, stubs `systemctl`, `ufw`, `sshd` and `timedatectl`, and uses `SB_ROOT=/`. Its steps:
  1. Create user `e2euser` with a key and a sudo file `server-manager-e2euser`, write `$CONF_DIR/alerts.conf`, make a key, and run `sb_backup_run`.
  2. Delete the user, the sudo file and `$CONF_DIR`.
  3. Run `sb_open` with the key, then `sb_restore_tool` and `sb_restore_users`.
  4. Assert that `id e2euser` works, the authorized_keys line is back, the sudo file is back with mode 440, `alerts.conf` is back, and the password hash in `/etc/shadow` matches the original.

  It prints `---- 0 failure(s)` at the end.
- [ ] **Step 5: Run** `tests/run.sh` (expected rc 0) and the e2e command (expected `---- 0 failure(s)`).
- [ ] **Step 6: Commit** with the message `feat(backup): Server backup menu, restore flow, help`.

## After the last task
- Run `tests/run.sh` and `tests/e2e_backup.sh`; both must pass.
- Final whole-branch review on opus. Critical and Important findings get fixed with a test that fails first. Minors are deferred and listed for the owner.
