# shellcheck shell=bash
# =============================================================================
#  44-docker/help.sh - help text (lines of 64 characters or less)
# =============================================================================

dk_help() {
    ui_text "Docker help" <<'EOF_HELP'
Docker runs this server's apps in containers.

Containers
  Every container, running first: CPU, RAM, ports and who it
  belongs to (Deploy app, Database, Cloudflare). Pick one to
  start, stop or restart it, read or follow its logs, open a
  shell in it, or see its details. Before stopping one of this
  tool's containers you are told what goes down. Logs of a
  Deploy app hide the values of its .env file.

Disk usage
  What Docker keeps on disk: images, containers, volumes and
  build cache. Free space removes stopped containers (never
  this tool's apps, database or tunnel), old builds and the
  build cache. All unused images is off unless you tick it.
  Volumes hold data - this tool never deletes them.

Open ports
  Docker opens published ports itself, so ufw does not block
  them. Bind them to 127.0.0.1, or put the app online with
  Deploy (Cloudflare / Tailscale) instead.

Log limits
  Caps every container's log (default 10 MB x 3 files) in
  /etc/docker/daemon.json. Docker restarts once; only
  containers created afterwards get the limit - Apply now
  recreates this tool's own. Disk usage can also empty logs
  over 100 MB (that log history is lost).

Install
  Docker Engine and the compose plugin, from Docker's official
  script (https://get.docker.com). If it fails, the reason is
  shown when it is a known one (wrong clock, full disk).

Elsewhere
  Memory limits: RAM Manager. Apps: Deploy. PostgreSQL:
  Database.
EOF_HELP
}
