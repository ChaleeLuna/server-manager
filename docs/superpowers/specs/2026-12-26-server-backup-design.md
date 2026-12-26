# Server backup and restore - design (round 2 of 5)

Date: 2026-12-26 · Status: approved by the owner in chat · Branch: `server-backup`

## Why
The owner runs one server alone. It just had a wrong clock and then a full disk. If it dies, or
they move to a new machine, they want to rebuild it from one file without remembering every
setting made through this tool. Today only the databases are backed up (Database > Backup, to
Google Drive, not encrypted). Everything else the tool set up is on that one disk only, including
the secrets: the Drive token, the Cloudflare tunnel token, Telegram, the Postgres passwords and
every app's `.env`.

## Decided with the owner
- **One encrypted file per backup, uploaded to Google Drive** (approach A below).
- **Encrypted with a key the server makes**: made on the first backup, shown once to write down,
  kept on the server root-only. Restore on a new server asks for it. A lost key = the backups
  cannot be read (the screens say so plainly).
- **App data in Docker volumes is left out** ("docker ยังไม่ต้องยุ่ง").
- The menu, the backup flow and the restore flow in "What the owner gets" were played back and
  confirmed as written.

## Approaches
- **A. One tar file, encrypted with gpg, uploaded with the rclone/Drive link the Database backup
  already uses.** Picked: the data is a few MB, gpg ships with Ubuntu, Drive is already
  connected, and one dated file is easy to see and copy by hand.
- B. restic (encrypted, deduplicated repository on Drive through rclone). Turned down: a new
  program and a new set of commands to learn at the worst moment (restore), and dedup buys
  nothing for a few MB.
- C. Copy `/etc` and lay it back. Turned down: it would overwrite what belongs to the new machine
  (network config, SSH host keys, machine-id) and could lock the owner out.

## What the owner gets

A new main-menu module **Server backup** (folder `lib/modules/48-backup/`, after Deploy):

```
 Server backup
   Backup now     - settings, users, firewall, database -> Drive
   Schedule       - now: off
   Backups        - list what is on Drive and on this server
   Restore        - rebuild this server from a backup
   Backup key     - show the key again (keep it off this server)
   Google Drive   - connected / not connected (same link as Database)
   Help
```
The header shows the last backup (`OK 2026-12-26 03:30, 2.1 MB, Drive OK` / `FAILED ...` /
`never`) and whether a key exists.

### The backup key
- Made on the first Backup now (or Schedule): 32 random characters from a 32-letter alphabet
  without look-alikes, shown in groups of 4 (`K7QM-...`). Stored in
  `/etc/server-manager/backup.key`, mode 600.
- Shown on a screen that says: write it down somewhere that is not this server (password
  manager); without it no backup can be restored. The owner must answer yes to "I wrote it down"
  before the first backup runs (backup by the timer never shows it; a timer run with no key
  fails with "no backup key yet - open Server backup once").
- **Backup key** shows it again after a yes/no. Changing the key is not offered (old backups
  would need the old key; YAGNI).

### What is inside one backup
A tar (gzip), then `gpg --symmetric --cipher-algo AES256 --batch --pinentry-mode loopback
--passphrase-file`. File name `server-<hostname>-<YYYY-MM-DD_HHMM>.tar.gz.gpg`. Inside:

| Part | What | Taken from |
|---|---|---|
| `manifest` | tool version, hostname, date, OS (`/etc/os-release` ID + VERSION_ID), which parts are present | made |
| `tool/` | all of `/etc/server-manager` **except** `backup.key` (alerts, telegram, rclone.conf, cloudflare.conf, cloudflared/, postgres/ (compose, env, settings, credentials), apps/ (app.conf, .env, compose.server.yml)) | copied |
| `state/` | `deploy-history.log` only (optimize marks are left out: restore does not redo those fixes, so Optimize should find them again) | copied |
| `users/` | one line per normal user (UID 1000-59999, plus the tool's own users are skipped: `gh-runner`): name, groups, shell, full name, password hash; each user's `authorized_keys`; the tool's sudo files `/etc/sudoers.d/server-manager-<user>` (not `server-manager-deploy`: it belongs to `gh-runner`, which is not restored); custom groups (GID 1000-59999) with members | `getent`, `/etc/shadow`, files |
| `system/` | timezone; swap size (if `/swapfile` is on) and swappiness; the tool's own drop-in files: `/etc/sysctl.d/90-server-manager-*`, `/etc/modules-load.d/server-manager-bbr.conf`, `/etc/security/limits.d/90-server-manager.conf`, `/etc/systemd/system.conf.d/90-server-manager.conf`, `/etc/systemd/journald.conf.d/90-server-manager.conf`, `/etc/systemd/resolved.conf.d/90-server-manager-dns.conf`, `/etc/ssh/sshd_config.d/*-server-manager-*.conf`, `/etc/fail2ban/jail.d/server-manager-sshd.local`, `/etc/apt/apt.conf.d/20auto-upgrades` when the tool wrote it, `/etc/docker/daemon.json` | copied |
| `firewall/` | ufw on/off, default policies, and the rules as commands (`ufw show added`) | `ufw` |
| `db/` | when PostgreSQL is installed and healthy: a fresh dump of every database + the roles, made the same way Database > Backup makes them | `db_backup_one`, `pg_dumpall --globals-only` |

Only parts that exist are written; the manifest lists them. Not inside: Docker volumes, app code
and releases (`/srv/apps`), GitHub runners (`/opt/actions-runner`), Tailscale state, SSH host
keys, logs, caches, locks.

### Backup now / the schedule
- The database dumps for a server backup are written into the work folder, not into `/var/backups/server-manager/postgres`, so no unencrypted copy is left behind; the run holds the Database lock (`db_with_lock`) while it dumps. *(builder-check call)*
- Same shape as the Database backup: a lock, a free-disk check, a work folder under
  `/var/backups/server-manager/server` (700), the encrypted file kept there, upload to
  `gdrive:server-manager/<hostname>/server/`, keep the newest **3 on the server** and **14 on
  Drive** (both editable in the menu's Schedule screen, 1-99), plain files removed right after
  encryption.
- Result line saved in `$STATE_DIR/server-last-backup` and sent to Telegram (OK and FAILED,
  like `db_notify`); `log` line too. Drive not connected = still a local backup, result says
  `Drive: not connected`, and the menu header nags.
- Schedule: off or a daily `HH:MM` (default suggestion 03:30), as a systemd timer
  (`server-manager-server-backup`) with a cron fallback, running `server-manager.sh
  --server-backup` with no screen - the same pattern as `db_schedule_set`.
- The Database part failing (Postgres down) does not stop the rest: the backup is written
  without `db/`, and the result says `PARTIAL: no database dump (PostgreSQL not running)`.

### Backups (list)
Drive copies and local copies with date and size, newest first (only shows).

### Restore
Made for a fresh server, works on any server:
1. **Find the file.** Choices: from Google Drive (connect it first if needed, through the same
   steps as Database > Google Drive), or a file path on this server (e.g. copied with `scp`). For
   Drive: list the host folders under `server-manager/`, pick the old server's name, pick a
   backup (newest first).
2. **Key.** Asks for the backup key (input hidden; dashes and spaces and case ignored). A wrong key
   says "wrong key or damaged file" and asks again (or Cancel).
3. **Check.** Opens the file into a temp folder (700, removed afterwards), reads the manifest,
   shows: old hostname, date, tool version, OS. A backup made by a newer tool version than this
   one: refuse, say "Updates first". A different OS version: warn, allow.
   **A server that is already in use** (this server has its own settings in
   `/etc/server-manager` beyond the Drive link and the key, or a PostgreSQL data folder):
   warn that restored settings replace this server's, and databases with the same name are
   replaced; go on only after typing `yes`. Before anything is replaced, the current
   `/etc/server-manager` is saved as `/var/backups/server-manager/before-restore-<stamp>.tar.gz`
   (600). *(builder-check call: restore is made for a fresh server; on a used one it replaces,
   it does not merge.)*
4. **Hostname.** When the backup's hostname differs from this server's: "Use the old name
   <old> for this server?" (yes = default). Yes: `hostnamectl set-hostname` (the existing
   `hostname_change` code), so Drive folders, Telegram messages and file names carry on as
   before. No: the restored `DB_DRIVE_DIR` that points at `server-manager/<old>/...` is
   rewritten to the new name, so the two servers never trim each other's Drive backups.
   *(builder-check call)*
5. **Choose.** A checklist, every present part ON:
   - `tool` Settings of this tool (Alerts, Telegram, Drive, Cloudflare, apps, Database settings)
   - `users` Users, their SSH keys and sudo
   - `system` Time zone, swap, tuning, fail2ban, Docker log limit
   - `firewall` Firewall rules
   - `db` Databases (installs PostgreSQL first)
   - `tunnel` Start the Cloudflare tunnel (only when `tool` is on and Cloudflare was connected)
6. **Apply, in this order**, each step printing `ok` / `skipped (why)` / `FAILED (why)`, a
   failure never stops the next step:
   1. `tool`: copy back into `/etc/server-manager`, keeping modes (600 files, 700 folders). The
      **current** `rclone.conf` is kept when this server already has a working Drive link.
      `backup.key` is written from the key just typed, so later backups use the same key.
      `state/deploy-history.log` goes back too. With `db` unticked, `postgres/` is **not**
      copied (it would make the tool think PostgreSQL is installed) and no Database timer is
      made. Then re-create the timers the restored settings ask for: Alerts on/off
      (`alerts_enable`), Database backup schedule (`db_schedule_set`, only with `db`), Server
      backup schedule.
   2. `users`: create missing groups, then missing users with the same name, groups, shell, full
      name and password hash (`useradd` then `usermod -p`); UIDs are not forced. A user that
      already exists keeps its password; missing SSH keys are **added** to its
      `authorized_keys` (never removed). Sudo files go back only after `visudo -cf` passes.
      Nothing on the new server is deleted.
   3. `system`: time zone through `timedatectl`; swap through `swap_create <MB>` when no swap is
      on; each drop-in file copied back, then: `sysctl --system`, `systemctl daemon-reload`,
      journald restart, fail2ban installed if missing and reloaded, Docker `daemon.json` only
      if Docker is installed (else held for the Database or tunnel step).
      **SSH drop-ins never lock the owner out** (builder-check call for the last three):
      - each is copied only after `sshd -t` passes with it, then one `ssh_reload` at the end;
      - port (`00-...-port.conf`): only after a yes/no that names the port ("Make sure your
        cloud provider's firewall lets port N in, or you will be locked out");
      - password off (`02-...-auth.conf`) and root login off (`01-...-root.conf`): only when at
        least one restored or existing non-root user with sudo has an SSH key - else skipped
        with the reason;
      - DenyUsers (`99-...-deny.conf`): written without the user running the restore (`$ADMIN`
        / `SUDO_USER`) and without any user that exists only on this new server.
   4. `firewall`: install ufw if missing; SSH ports from the (new) sshd config are allowed
      first; then each saved rule is replayed (`ufw <rule>`); then the saved on/off and default
      policies. A rule that fails is listed, the rest go on.
   5. `db`: install Docker if needed (`docker_install`), write the held Docker `daemon.json`
      and restart Docker, start PostgreSQL from the restored `postgres/` settings (same image,
      same superuser password), wait healthy, restore the roles, then each database with the
      existing restore code (`db_restore`). With `tool` unticked, Database settings are not
      restored and this step installs PostgreSQL fresh.
   6. `tunnel`: install Docker if needed (and write the held `daemon.json`), then start
      cloudflared (`dp_cfd_compose up -d`).
7. **What's left** - a final screen (also saved to `$STATE_DIR/restore-todo.txt`):
   - Tailscale: Deploy > Tailscale > Log in (if any app used `private`).
   - GitHub runners: for each app, Deploy > Apps > <app> > reinstall the runner (needs a new
     token from GitHub), then push or re-run the workflow to deploy it.
   - Public apps: the tunnel points at app names; they answer once deployed.
   - App data in Docker volumes was not in the backup.
   - Any FAILED lines from above, repeated.
   - "Turn the old server off once this one works: two servers with the same Telegram bot and
     Drive folder both send alerts and both upload backups."

## Constraints
- Same rules as the rest of the tool: bash, `UI_NOTAGS=1` menus with "Item - text" items of at
  most 62 characters, help lines at most 64, titles that the ui tests can read, English UI.
- No python. jq only through `dp_need_jq` if needed at all. gpg: install `gnupg` with apt when
  missing.
- The key never appears on a command line (`--passphrase-fd` / `--passphrase-file` only), never in
  logs, never in Telegram messages.
- Every file the tool writes that holds a secret: mode 600, folders 700.
- Restore never deletes anything on the new server and never changes a password of a user that
  already exists.
- Tests: unit tests in the Docker test image with stubs, as the other suites; one e2e script that
  makes a real backup and restores it inside a throw-away container (never on the developer's
  machine).

## Non-goals
- Docker volumes / app data (owner's call).
- Backing up app code, releases or runners; restoring Tailscale.
- Changing the key, several keys, or key escrow.
- Restoring to a non-Ubuntu/Debian system.
- Merging two servers' settings beyond "add what is missing".

## Anti-goals (would be a failure even if it works)
- A restore that locks the owner out of SSH.
- The key or any secret readable by non-root, sent anywhere, or written into the backup itself.
- A backup that silently skips a part: every skipped part is named in the result.

## Left to the builder
- Function and file names inside `48-backup/`, and how the Drive helpers are shared with
  Database (moving `db_rclone`/`db_drive_*` to a shared file is fine).
- The exact manifest format and the user-list format (plain `key=value` / `|`-separated lines).
- The help text.
