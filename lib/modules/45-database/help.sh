# shellcheck shell=bash
# 45-database/help.sh - help text
db_help() {
    db_load
    ui_text "Database - help" <<EOF2
WHAT THIS IS
  One PostgreSQL for this server, running in Docker (container $DB_CT).
  Its settings are in $DB_COMPOSE,
  its data in $DB_DATA.
  Start with: Install PostgreSQL, then DB users > Create a user.

CONNECT AN APP (docker compose)
  Give each app its own user and database: DB users > Create a user.
  Show connection info gives the URL, for example
    postgresql://shop:PASSWORD@$DB_CT:5432/shop
  and the lines to add to the app's compose file:
    services:
      app:
        networks: [$DB_NET]
    networks:
      $DB_NET:
        external: true

ONLY THIS SERVER CAN REACH IT
  The port is 127.0.0.1:$DB_PORT - not reachable from the internet.
  Docker would open a public port past the firewall (UFW), so the tool
  never does that. To use a database tool from your computer, use an
  SSH tunnel:
    ssh -L 5432:127.0.0.1:$DB_PORT you@this-server
  then connect to localhost:5432.

BACKUPS
  Backup now / Backup schedule make one file per database
  ($DB_BACKUP_DIR/<db>_<date>.dump) plus _roles_<date>.sql (users).
  A backup counts only when the file can be read back.
  Kept: $DB_KEEP_LOCAL per database here, $DB_KEEP_DRIVE on Google Drive.
  Every run sends one Telegram message when Alerts has Telegram set up.

GOOGLE DRIVE
  The server has no browser, so the login happens on your computer:
    1. install rclone (https://rclone.org/downloads/)
    2. run the command that Connect Google Drive shows
    3. paste the line it prints into: Google Drive > Connect Google Drive
  Does the login end again and again? Use your own Google client ID
  (Connect asks for it) and publish the app in Google Cloud: while it
  is in Testing, Google ends every login after 7 days.
  Copies go to the folder $DB_DRIVE_DIR (not encrypted),
  one folder per app:  <app>/<app>-2026-12-30-03-00-00.dump
  A database without an app has a folder with its own name; the users
  are in _roles. Backups made before v1.17 move there by themselves.
  rclone uses full Drive access (scope "drive"), so it can also read the
  backups made by this server before - needed to restore on a new server.

RESTORE
  Restore > From this server / From Google Drive, then Same name (the old
  database is backed up first, then replaced) or New name (to look first).

A NEW SERVER
  Install PostgreSQL, connect the same Google Drive folder, then
  Restore > From Google Drive for each database. Missing users are created
  with a new password - update the apps. The _roles_ file has the old
  users for manual use:  docker exec -i $DB_CT psql -U postgres < file

UPGRADE
  Upgrade changes the image inside the same major version (17.x -> 17.y),
  after a backup. A new major version (17 -> 18) needs: Backup now,
  install a new server/data folder with the new version, Restore.
EOF2
}
