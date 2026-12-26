# shellcheck shell=bash
# =============================================================================
#  48-backup/help.sh - Server backup help
# =============================================================================

sb_help() {
    ui_text "Server backup help" <<'EOF_HELP'
One encrypted file holds what this tool set up on this server,
so a new server can be rebuilt from it.

What is saved
  Settings of this tool: Alerts, Telegram, Google Drive,
  Cloudflare, Deploy apps (app.conf, .env), Database settings.
  Users (password, SSH keys, sudo), custom groups.
  Time zone, swap size, tuning, fail2ban, SSH settings made
  here, the Docker log limit, firewall rules.
  A fresh dump of every database and its users.

What is NOT saved
  App data in Docker volumes, app code (it comes from GitHub
  again), GitHub runners, Tailscale, SSH host keys, logs.

The backup key
  Made on the first backup and shown once. Write it down
  somewhere that is not this server. Without it no backup can
  be opened - not by you, not by anyone. Backup key shows it
  again while this server still works.

Where backups go
  /var/backups/server-manager/server and, when Google Drive
  is connected, server-manager/<server name>/server on Drive.
  Schedule sets a daily time and how many copies to keep.

Restoring a server
  1. Install this tool on the new server.
  2. Server backup > Restore: pick the backup on Drive (or a
     file copied with scp), type the key.
  3. Tick what to put back. Nothing is deleted. SSH changes
     that could lock you out are asked or skipped.
  4. Read "What's left": runners, deploys, Tailscale.
  5. Turn the old server off once the new one works.
EOF_HELP
}
