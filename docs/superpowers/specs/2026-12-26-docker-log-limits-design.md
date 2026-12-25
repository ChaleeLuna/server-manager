# Docker log limits - design (round 1 of 5)

Date: 2026-12-26 · Status: approved by the owner in chat · Branch: `docker-log-limits`

Rounds agreed with the owner: 1 log limits · 2 full backup + restore on a new server ·
3 container alerts, morning report, disk-full forecast, automatic restore test ·
4 Deploy resource limits, staging, scheduled jobs · 5 SSH 2FA, change history.

## Why
Docker keeps every container's log with no size limit (no `/etc/docker/daemon.json` is written by
this tool). A chatty app can fill the disk quietly - the owner just had a full disk. One setting
fixes it for all future containers.

## What the owner gets
- Docker menu item `logs "Log limits - cap each container's log (now: <state>)"`, where state is
  `unlimited` or e.g. `10m x 3`. It opens a small menu:
  - **Set limit** - asks size per file (default `10m`) and number of files (default `3`); checks
    `^[1-9][0-9]*[kmg]$` and 1-20.
  - **Containers without a limit** - lists them (only shows).
  - **Apply to this tool's containers now** - recreates Database, Deploy apps (current release)
    and cloudflared so they pick the limit up (asks first; a few seconds of downtime each).
- Setting the limit:
  1. Reads `/etc/docker/daemon.json` (missing = `{}`), refuses to touch it when it is not valid
     JSON (says so), saves a copy as `daemon.json.bak`, writes the merged file with jq:
     `."log-driver" = "json-file" | ."log-opts"."max-size" = <size> | ."log-opts"."max-file" = "<n>"`
     (other keys kept).
  2. Before restarting Docker, asks yes/no and names the containers that will NOT come back by
     themselves (running ones whose restart policy is `no`).
  3. `systemctl restart docker`; if Docker does not come back, restores `daemon.json.bak`,
     restarts again and shows `journalctl -u docker -n 50` as the place to look.
  4. Then shows which running containers still have no limit, and that new limits apply only to
     containers created from now on: Deploy apps get it on their next deploy; the rest with
     "Apply to this tool's containers now" or by recreating them.
- Disk usage: the table gains a `Container logs  <size>` line (sum of each container's
  `.LogPath` file), and the Free space checklist gains `biglogs "Shrink big logs - over 100 MB:
  <n>, frees <size>"` (OFF): empties those log files with `truncate -s 0` (container keeps
  running; that log history is lost - the line says so in the checklist text).

## Non-goals
Other log drivers (journald, loki), per-container limits in compose files, log shipping.

## Anti-goals
- Losing the owner's other daemon.json settings, or leaving Docker down after a bad file.
- Restarting Docker without saying which containers stay stopped.

## Constraints
House menu style (`UI_NOTAGS=1`, items <= 62 chars, real breadcrumbs). jq via `dp_need_jq`
(installs when missing). Tests: stubs in `tests/docker_test.sh` (daemon.json path is a variable,
`DK_DAEMON_JSON`), plus checks in `tests/e2e_docker.sh` that only read real Docker.

## Approaches
One sensible way: the daemon-wide default in daemon.json (what Docker documents). Rejected:
adding `logging:` to every compose file (only covers Deploy apps, not the owner's other
containers) and logrotate on the json files (fights Docker's own writer, `copytruncate` loses lines).

## Left to the builder
File split (`logs.sh` in 44-docker), exact wording beyond the texts above.
