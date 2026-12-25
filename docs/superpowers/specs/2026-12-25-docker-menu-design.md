# Docker menu - design

Date: 2026-12-25 · Status: approved by the owner (design as proposed in chat) · Branch: `docker-menu`

## Why

The owner runs one server by themself, and everything they deploy runs in Docker: apps from the
Deploy menu, PostgreSQL from the Database menu, cloudflared. The trigger: the disk filled up while
installing Tailscale, and there was nowhere in the tool to see what Docker was using, or what was
running. Docker today is spread over four places:

- installing Docker is only inside Database > Install PostgreSQL (`db_install_docker`); Deploy has
  no way to install it and does not check for it
- cleanup is one OFF-by-default line in Disk Manager > Free disk space (`docker system prune -f`)
- container memory limits are in RAM Manager
- logs exist only for Deploy apps (Deploy > Logs)

Success: from one main-menu entry the owner can see what runs, read its logs, start / stop /
restart it, see and free Docker's disk space, see containers that bypass the firewall, and install
Docker - without typing docker commands.

## Goals

A new main-menu module **Docker** (`lib/modules/44-docker/`, listed just before Database):

```
Docker                              12 running · 3 stopped · 18.4 GB used
  Containers  - list, start/stop/restart, logs, shell
  Disk usage  - images, build cache, volumes; free space
  Open ports  - containers reachable from outside (firewall bypass)
  Install     - Docker Engine + compose plugin (official script)
  Help        - what each part does
```

Main-menu line: `register_module "Docker" "containers, logs, disk use, open ports" dk_menu`.
Menus follow the house style: `UI_NOTAGS=1`, items "<Item> - <what it does>", at most 62
characters; pickers keep their tags.

### Header / states
*Builder call:* "ready" = the `docker` command + the compose plugin + the daemon running
(`docker_ready`). The compose 2.24.4 floor stays a Deploy check (`dp_compose_version_ok`).
- Docker not installed: text "Docker is not installed." and only Install and Help work (the
  other items say "Install Docker first: Docker > Install.").
- Docker installed but the compose plugin missing: text says so; Install offers
  `apt-get install -y docker-compose-plugin`, falling back to `docker-compose-v2` (today's two
  package names), run with `run_visible`.
- Installed but the daemon is not running: text says so, and an extra item
  `start "Start Docker - systemctl enable --now docker"` appears first.
- Running: "<n> running · <m> stopped · <size> used" (size = sum of `docker system df` sizes).

### Containers
- Picker (tags = container names) of all containers (`docker ps -a`), each line:
  `<state> · <CPU%> <RAM> · <ports or -> · <owner>`; running first, then by name.
  CPU / RAM from one `docker stats --no-stream` call; stopped ones show `-`.
- Owner label, so the owner knows what a container belongs to:
  - `Deploy: <app>` - compose project `sm-<app>` (label `com.docker.compose.project`)
  - `Database` - `server-manager-postgres`
  - `Cloudflare` - `server-manager-cloudflared`, `server-manager-quick-*`
  - otherwise the compose project name, or nothing
- After picking one, an action menu titled "Container: <name>":
  - Start / Stop / Restart (`docker start|stop|restart`), each shown when it makes sense
  - Logs - last 200 lines (`docker logs --tail 200 -t`) in the text viewer
  - Follow logs - live (`docker logs -f --tail 50`), Ctrl+C returns to the menu
  - Shell - `docker exec -it <ct> sh -c 'command -v bash >/dev/null && exec bash || exec sh'`
    (running only)
  - Details - image, created, restart policy, ports, networks, mounts (only shows)
- Containers this tool manages get a confirmation before Stop / Restart that names the effect
  and the better place:
  - Deploy app: "<app>'s website goes down until you start it or deploy again. (Deploy > Apps)"
  - Database: "Apps that use the database stop working. (Database > Stop)"
  - Cloudflare: "Public apps go offline."
- Logs of a Deploy app container go through `dp_mask <app>` (its .env values hidden), same as
  Deploy > Logs.

### Disk usage
- Text view: `docker system df` turned into plain lines - images (total / unused), containers
  (stopped), volumes (total / not used by any container), build cache - and free space on the
  Docker data root (`docker info -f '{{.DockerRootDir}}'`, `df`).
- "Free space" checklist (each line shows what it would free, from `docker system df`):
  - Stopped containers - removed one by one with `docker rm` (ON). *Builder call:* this tool's own
    containers are never removed here (names `server-manager-*`, compose projects `sm-*`): a
    stopped Deploy app only comes back by deploying again, so removing it would turn "start it
    again" into "redeploy". The line says "(not this tool's apps, database or tunnel)".
  - Dangling images (old builds, `<none>`) - `docker image prune -f` (ON)
  - Build cache - `docker builder prune -f` (ON; note: next build is slower)
  - All unused images - `docker image prune -a -f` (OFF; note: pulled again when needed)
  - Never volumes. Unused volumes are only listed (name, size if known) with the line
    "Volumes hold data (databases, uploads) - this tool never deletes them."
- Like Disk Manager's cleanup: shows the free space before / after on the data root.
- Safe for Deploy: a rollback rebuilds the previous release (`_dp_rollback_run` calls
  `dp_build`), so removing unused images never breaks a rollback, it only makes it slower.
- Disk Manager > Free disk space keeps its Docker line, but it now runs the same safe set
  (stopped containers + dangling images + build cache) instead of `docker system prune -f`,
  and its text points to Docker > Disk usage for the rest.

### Open ports
- Lists every published port of running containers whose host IP is not 127.0.0.1 / ::1
  (from `docker ps --format '{{.Names}}\t{{.Ports}}'`, e.g. `0.0.0.0:8080->80/tcp`):
  `<container>  <host ip>:<port> -> <container port>`.
- Above the list, why it matters: "Docker opens these ports itself - ufw does not block them."
- Under it, the fix: "Bind to this server only: ports: ["127.0.0.1:8080:80"], or remove ports
  and reach the app through Deploy (Cloudflare / Tailscale)."
- None: "No container is reachable from outside. Good."

### Install
- Moves `db_install_docker` / `db_have_docker` / `_db_compose_missing` / `db_need_docker` to a
  shared file `lib/shared/docker.sh` as `docker_install`, `docker_ready`, `docker_need <title>`;
  Database keeps its messages (calls the shared ones). Same official script
  (`curl -fsSL https://get.docker.com | sh`), run with `run_visible` so the output and the
  exit code stay on screen, then `systemctl enable --now docker`.
- *Builder call:* `docker_install <title> <come-back path>` - the caller passes its own title and
  where to come back to ("Database > Install PostgreSQL", "Deploy > Apps > Add app",
  "Docker > Install"), so Database keeps its wording; the install output is also saved
  (`tee` to a temp file) so the reason can be read from it. Database and Deploy get the same
  on-screen output and "Press Enter" pause as Docker > Install.
- On failure the message gives the likely reason when the output shows it:
  "not valid yet" -> the server clock is wrong (Server Settings > Date & time > Sync ON);
  "No space left on device" -> the disk is full (Disk Manager > Free disk space).
- Deploy > Apps > Add app checks Docker first (`docker_need "Add app" "Deploy > Apps > Add app"`):
  not installed -> offers the installer; daemon stopped -> says how to start it; compose older
  than 2.24.4 -> says to update it (Updates menu) - instead of failing later at deploy time.

### Help
Short help text in the house style (64 columns or less): what each part does, the firewall
note, "volumes are never deleted", where Deploy / Database containers are managed.

## Non-goals
- Creating or editing compose files, running new containers, `docker run` forms.
- Registries / logins / pulling chosen images.
- Deleting volumes, networks or single images (cleanup only through the prune commands above).
- Removing single containers (stopped ones go with "Stopped containers").
- Memory limits (stay in RAM Manager; Docker help points there).
- Telegram messages (nothing here is a background event).

## Anti-goals (failure even if it "works")
- Any path that deletes a volume or the PostgreSQL data folder.
- Stopping a Deploy / Database / Cloudflare container without saying what goes down.
- Showing a Deploy app's secrets in logs.
- Breaking Database's and Deploy's existing behavior and messages.

## Constraints
- bash 4+, works under whiptail, dialog and the plain UI; runs as root like the rest.
- No new dependency (jq already required by Deploy; use `docker ... --format` where possible).
- Tests in `tests/docker_test.sh` with the same stub style as `tests/deploy_test.sh`
  (docker stubbed through `_docker_reply`, UI logged); `tests/ui_test.sh` notags / breadcrumb /
  length checks cover the new menus.
- Moving the installer must keep `tests/db_test.sh` green.

## Approaches
Only one fits the project: a new module that follows the existing module layout, plus one
shared helper file for the Docker installer. Rejected:
- Extending Disk Manager / RAM Manager with more Docker items: the owner asked for one place.
- Bundling a third-party TUI (lazydocker, ctop): new downloads to keep updated, its own keys and
  look, and no knowledge of Deploy / Database containers or the firewall issue.

## Left to the builder
- Exact wording of messages beyond the ones fixed above; column layout of the picker line.
- How sizes are parsed from `docker system df` (`--format '{{json .}}'` is fine).
- File split inside `lib/modules/44-docker/` (e.g. containers.sh, disk.sh, ports.sh, menu.sh,
  help.sh).
