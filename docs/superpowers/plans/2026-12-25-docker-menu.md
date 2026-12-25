# Docker menu Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A main-menu **Docker** module that shows containers, their logs and Docker's disk use, starts, stops and restarts containers, frees space safely, lists containers that bypass the firewall, and installs Docker. One shared installer serves Docker, Database and Deploy.

**Architecture:** New module `lib/modules/44-docker/` (UI on top of small functions that parse `docker ... --format` output). The installer and the "is Docker ready" checks move from `45-database/docker.sh` into `lib/shared/docker.sh`. Database and Deploy call them, and Disk Manager's Docker line reuses the module's safe cleanup.

**Tech Stack:** bash 4+, whiptail / dialog / plain UI (`lib/ui.sh`), docker CLI and compose plugin, jq (already needed by Deploy).

**Spec:** `docs/superpowers/specs/2026-12-25-docker-menu-design.md`

## Global Constraints

- Menus: `UI_NOTAGS=1`, items "<Item> - <what it does>", at most 62 characters; pickers keep their tags.
- Every "A > B" text in `lib/` names items that are really shown (`tests/ui_test.sh` `stale_breadcrumbs`); use " / " for web UI paths.
- Help text lines at most 64 characters.
- Main menu: `register_module "Docker" "containers, logs, disk use, open ports" dk_menu`, folder `44-docker` (before Database).
- "Ready" = `docker` command + compose plugin + daemon running. The compose 2.24.4 floor stays in Deploy (`dp_compose_version_ok`).
- Never delete volumes. Never remove this tool's containers in cleanup (names `server-manager-*`, compose projects `sm-*`).
- Logs of a Deploy app container (`sm-<app>`) go through `dp_mask <app>`.
- No new dependency. No python. Tests run in Docker: `tests/run.sh` (all suites), single file `docker run --rm -v "$PWD:/src:ro" server-manager-test bash /src/tests/<file>.sh [test_name]`.
- Commit by path; messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. Port strings Docker really prints: several ports per container, IPv6 `[::]:8080->80/tcp`, ranges `0.0.0.0:8000-8001->8000-8001/tcp`, unpublished `80/tcp`. Open ports must list only the outside-bound ones, once each (Task 5 tests).
2. A server with no containers at all, or only stopped ones: the picker and the header must say so instead of showing an empty menu (Task 3 tests).
3. A container with no compose label, or a name that only starts like ours (`server-manager-postgres-old`, `sm-x` from another tool). The owner label and protection follow exact names and `sm-<existing app>` only (Task 3 tests).
4. `docker system df` sizes in mixed units (`1.2GB`, `512MB`, `0B`, `12.5kB`) and "reclaimable" with a percent `(45%)`. Sums and lines must not break (Task 4 tests).
5. The daemon stops while the menu is open: every action reports the docker error instead of a blank screen (Task 3 test `test_action_reports_docker_error`).

---

### Task 1: Shared Docker readiness and installer

**Files:**
- Create: `lib/shared/docker.sh`
- Modify: `lib/modules/45-database/docker.sh` (remove `db_have_docker`, `_db_compose_missing`, `db_need_docker`, `db_install_docker` bodies; keep the names as thin wrappers so every existing caller and test works)
- Test: `tests/docker_test.sh` (new; harness copied from `tests/deploy_test.sh` `setup_env`, sourcing `lib/shared/*.sh`, `12-alerts`, `45-database`, `47-deploy`, `44-docker`), `tests/db_test.sh` stays green unchanged

**Interfaces:**
- Produces:
  - `docker_state` prints one word: `none` (no docker command), `nocompose`, `stopped` (daemon down), `ready`
  - `docker_ready` returns 0 when the state is `ready`
  - `docker_need <title> <come-back path>` returns 0 when ready. Otherwise it shows what to do and returns 1: `none` offers `docker_install`; `nocompose` offers `docker_install_compose`; `stopped` gives the text "Docker is installed but not running. Start it: Docker > Start Docker (or: systemctl start docker)"
  - `docker_install <title> <come-back path>` returns 0 when ready afterwards. It asks yes/no first, using today's text from `db_install_docker`. It runs `run_visible "Installing Docker" bash -c 'curl -fsSL https://get.docker.com | sh 2>&1 | tee "$1"; exit ${PIPESTATUS[0]}' _ "$out"` and then `systemctl enable --now docker`
  - `docker_install_compose <title>` runs `apt-get install -y docker-compose-plugin || apt-get install -y docker-compose-v2` through `run_visible`
  - `docker_fail_hint <output file>` prints a hint line or nothing: "not valid yet" → "The server clock is wrong: Server Settings > Date & time > Sync ON"; "No space left on device" → "The disk is full: Disk Manager > Free disk space"
- Consumes: `run_visible`, `ui_yesno`, `ui_msg`, `log` (lib/ui.sh, lib/core.sh)

- [ ] **Step 1: Write the failing tests** in `tests/docker_test.sh`:
  - `test_state_words`: with `_docker_reply` returning failure for `compose version`, the state is `nocompose`; with failure for `info`, it is `stopped`; with all OK, it is `ready`; with `docker` unset (`unset -f docker; PATH=/nonexistent`), it is `none`
  - `test_install_failure_shows_clock_hint`: `curl` prints `E: Release file ... is not valid yet` and fails; `ANSWERS=yes docker_install "Database" "Database > Install PostgreSQL"`; then ui.log contains `Server Settings > Date & time > Sync ON` and `then come back to: Database > Install PostgreSQL`
  - `test_install_failure_shows_disk_hint`: the same with `No space left on device`; ui.log contains `Disk Manager > Free disk space`
  - `test_need_stopped_says_how_to_start`: `info` fails; `docker_need "Add app" "Deploy > Apps > Add app"` returns 1; ui.log contains `Docker > Start Docker`
  - `test_need_none_offers_install`: state `none`, answer `no`; it returns 1, ui.log has a YESNO titled `Install Docker`, and `curl` was not called
- [ ] **Step 2: Run** `docker run --rm -v "$PWD:/src:ro" server-manager-test bash /src/tests/docker_test.sh`. Expected: all 5 FAIL (functions not defined).
- [ ] **Step 3: Implement** `lib/shared/docker.sh` as given in Interfaces, and turn the four Database functions into wrappers:
  - `db_have_docker` → `docker_ready`, except the daemon check. Keep today's meaning: command + compose.
  - `db_need_docker` → `docker_need "Database" "Database > Install PostgreSQL"`
  - `db_install_docker` → keeps the `nocompose` behavior `test_compose_plugin_missing_no_get_docker` expects (message with `docker-compose-v2`, no get.docker.com), then calls `docker_install "Install Docker" "Database > Install PostgreSQL"`
- [ ] **Step 4: Run** `tests/run.sh`. Expected: rc 0, and `docker_test` and `db_test` both "passed" in full.
- [ ] **Step 5: Commit** `git commit -m "feat(docker): shared Docker readiness checks and installer" -- lib/shared/docker.sh lib/modules/45-database/docker.sh tests/docker_test.sh`

### Task 2: Module, main-menu entry, header states

**Files:**
- Create: `lib/modules/44-docker/module.sh` (header listing, `source_module_files`, `register_module`), `lib/modules/44-docker/menu.sh`
- Test: `tests/docker_test.sh`, `tests/ui_test.sh` (add `test_notags_docker`)

**Interfaces:**
- Consumes: `docker_state`, `docker_install`, `docker_install_compose` (Task 1)
- Produces:
  - `dk_menu`, the main loop
  - `dk_header` prints the header line(s) for the current state
  - `dk_counts` prints "<running> <stopped>"
  - `dk_used_bytes` prints the sum of the sizes in `docker system df` (it uses `dk_to_bytes`, Task 4; until then it returns 0)
  - Menu tags: `start`, `containers`, `disk`, `ports`, `install`, `help`

- [ ] **Step 1: Write the failing tests:**
  - `test_header_not_installed`: state `none` → header contains `Docker is not installed.`; with `ANSWERS=$'containers\n'`, ui.log contains `Install Docker first: Docker > Install.`
  - `test_header_stopped_offers_start`: state `stopped` → the menu text contains `not running`; answering `start` runs `systemctl enable --now docker` (stub log)
  - `test_header_counts`: `docker ps -a --format '{{.State}}'` replies `running`, `running`, `exited` → header contains `2 running · 1 stopped`
  - `test_notags_docker` in ui_test: `assert_notags /src/lib/modules/44-docker/menu.sh "Docker"` (extend with "Container: …" and "Docker disk" titles as Tasks 3–4 add them)
- [ ] **Step 2: Run** the docker and ui test files. Expected: the new tests FAIL.
- [ ] **Step 3: Implement.** Items: `start "Start Docker - systemctl enable --now docker"` (only when stopped), `containers "Containers - list, start/stop/restart, logs, shell"`, `disk "Disk usage - images, build cache, volumes; free space"`, `ports "Open ports - containers reachable from outside"`, `install "Install - Docker Engine + compose plugin"`, `help "Help - what each part does"`. When ready, `install` shows "Docker is ready: <docker --version>". When the state is `nocompose`, it runs `docker_install_compose "Docker"`.
- [ ] **Step 4: Run** `tests/run.sh`. Expected: rc 0.
- [ ] **Step 5: Commit** `feat(docker): Docker menu with install and start` with `lib/modules/44-docker tests/docker_test.sh tests/ui_test.sh`.

### Task 3: Containers - list, owner, actions, protection

**Files:**
- Create: `lib/modules/44-docker/containers.sh`
- Modify: `lib/modules/44-docker/menu.sh` (the `containers` item)
- Test: `tests/docker_test.sh`

**Interfaces:**
- Consumes: `dp_list_apps`, `dp_mask <app>` (Deploy), `DB_CT`, `DP_CFD_CT`
- Produces:
  - `dk_owner <name> <compose project>` prints `Deploy: <app>`, `Database`, `Cloudflare`, the project name, or empty
  - `dk_owned <name> <project>` returns 0 for this tool's containers: exact `$DB_CT`, exact `$DP_CFD_CT`, `server-manager-quick-<existing app>`, or project `sm-<existing app>`
  - `dk_container_items` prints picker pairs, one container per line: "<name>\t<state> · <cpu> <mem> · <ports or -> · <owner>"; running first, then by name
  - `dk_container_menu <name>`

- [ ] **Step 1: Write the failing tests:**
  - `test_owner_labels`: with app `shop` existing, `dk_owner x sm-shop` gives `Deploy: shop`; `dk_owner server-manager-postgres ""` gives `Database`; `dk_owner server-manager-cloudflared ""` gives `Cloudflare`; `dk_owner web blog` gives `blog`
  - `test_owned_is_exact`: `dk_owned server-manager-postgres-old ""` is false; `dk_owned x sm-unknown` is false when no app `unknown` exists; `dk_owned x sm-shop` is true
  - `test_items_running_first`: the `docker ps -a` stub returns `b|exited|...` and `a|running|...` → the first item is `a`; a stopped container shows `-` for CPU and RAM
  - `test_no_containers_says_so`: an empty `ps` → ui.log contains `No containers yet.` and no MENU picker
  - `test_stop_owned_asks_with_effect`: container of project `sm-shop`, answers `stop` then `no`; ui.log contains `shop's website goes down` and `Deploy > Apps`, and the docker log has no `stop`
  - `test_stop_other_no_question`: container `web` of project `blog`, answer `stop` → docker log has `stop web`, and ui.log has no YESNO
  - `test_logs_of_app_are_masked`: `.env` of shop holds `K=secretvalue`, `docker logs` prints `key=secretvalue` → ui.log has `key=***`
  - `test_action_reports_docker_error`: `docker restart` fails with `Cannot connect to the Docker daemon` → ui.log contains that text
- [ ] **Step 2: Run** `tests/docker_test.sh`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement.** Use one `docker ps -a --format '{{.Names}}|{{.State}}|{{.Ports}}|{{.Label "com.docker.compose.project"}}'` and one `docker stats --no-stream --format '{{.Name}}|{{.CPUPerc}}|{{.MemUsage}}'`.
  - Action menu title: `Container: <name>`
  - Items: `start`/`stop`/`restart` (only those that apply to the state), `logs "Logs - last 200 lines"`, `follow "Follow logs - live, Ctrl+C to go back"`, `shell "Shell - a command line inside it"` (running only), `details "Details - image, ports, networks, mounts (only shows)"`
  - Confirmation texts, verbatim from the spec:
    - Deploy app: "<app>'s website goes down until you start it or deploy again. (Deploy > Apps)"
    - Database: "Apps that use the database stop working. (Database > Stop)"
    - Cloudflare: "Public apps go offline."
  - Shell: `docker exec -it <ct> sh -c 'command -v bash >/dev/null && exec bash || exec sh'` after `clear`
- [ ] **Step 4: Run** `tests/run.sh`. Expected: rc 0, including the `stale_breadcrumbs` check (Deploy > Apps and Database > Stop must be shown items).
- [ ] **Step 5: Commit** `feat(docker): containers - list, actions, logs, shell`.

### Task 4: Disk usage and safe cleanup (Docker and Disk Manager)

**Files:**
- Create: `lib/modules/44-docker/disk.sh`
- Modify: `lib/modules/44-docker/menu.sh` (the `disk` item), `lib/modules/60-disk/cleanup.sh` (its `docker` item)
- Test: `tests/docker_test.sh`

**Interfaces:**
- Consumes: `dk_owned` (Task 3), `human_kb` (lib/core.sh)
- Produces:
  - `dk_to_bytes <size>` turns `1.2GB` / `512MB` / `12.5kB` / `0B` into whole bytes; a trailing ` (45%)` is ignored
  - `dk_df_text` prints the disk-usage text
  - `dk_removable_stopped` prints the names of stopped containers that are not `dk_owned`
  - `dk_clean_safe` removes those stopped containers, then runs `docker image prune -f` and `docker builder prune -f`, printing what it did
  - `dk_cleanup_menu`, the checklist

- [ ] **Step 1: Write the failing tests:**
  - `test_to_bytes`: `1.2GB` gives 1200000000, `512MB` gives 512000000, `12.5kB` gives 12500, `0B` gives 0, and `3.1GB (45%)` gives 3100000000
  - `test_df_text_lines`: with a `docker system df --format '{{json .}}'` stub of 4 JSON lines (Images, Containers, Local Volumes, Build Cache), the text contains `Images`, `Build cache`, `Volumes` and `never deletes them`
  - `test_cleanup_spares_our_containers`: stopped `server-manager-postgres`, `sm-shop-web-1` (project `sm-shop`) and `old-thing` → `dk_removable_stopped` gives exactly `old-thing`
  - `test_cleanup_never_touches_volumes`: run `dk_clean_safe`, then `dk_cleanup_menu` with every box ticked → the docker log has no `volume` and no `system prune`
  - `test_all_unused_images_off_by_default`: the checklist args contain `allimages` with `OFF`, and `stopped`, `dangling`, `cache` with `ON`
  - `test_disk_manager_uses_safe_cleanup`: Disk Manager cleanup with `docker` ticked → the docker log has `image prune -f` and no `system prune`
- [ ] **Step 2: Run** `tests/docker_test.sh`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement.**
  - Checklist title: `Docker disk`.
  - Items: `stopped "Stopped containers - not this tool's apps, database or tunnel"` ON, `dangling "Old builds - <none> images"` ON, `cache "Build cache - next build is slower"` ON, `allimages "All unused images - pulled again when needed"` OFF.
  - Before and after, show the free space of `docker info -f '{{.DockerRootDir}}'` (via `df -Pk`), as Disk Manager does.
  - Unused volumes are only listed (`docker volume ls -qf dangling=true`).
  - Disk Manager's `docker` item text becomes "Docker - old builds, build cache, stopped containers". It calls `dk_clean_safe` and prints "More: Docker > Disk usage".
- [ ] **Step 4: Run** `tests/run.sh`. Expected: rc 0.
- [ ] **Step 5: Commit** `feat(docker): disk usage and safe cleanup; Disk Manager uses it`.

### Task 5: Open ports

**Files:**
- Create: `lib/modules/44-docker/ports.sh`
- Modify: `lib/modules/44-docker/menu.sh` (the `ports` item)
- Test: `tests/docker_test.sh`

**Interfaces:**
- Produces:
  - `dk_open_ports` prints "<container>\t<host ip>:<port> -> <container port>" for every published port bound outside 127.0.0.1 / ::1
  - `dk_ports_text` prints the screen text

- [ ] **Step 1: Write the failing tests:**
  - `test_open_ports_parsing`: the `docker ps` stub gives `web|0.0.0.0:8080->80/tcp, [::]:8080->80/tcp, 127.0.0.1:9000->9000/tcp` and `db|5432/tcp` and `r|0.0.0.0:8000-8001->8000-8001/tcp` → exactly 3 lines: web `0.0.0.0:8080 -> 80/tcp`, web `[::]:8080 -> 80/tcp`, r `0.0.0.0:8000-8001 -> 8000-8001/tcp`
  - `test_ports_text_explains_fix`: with an open port, the text contains `ufw does not block them` and `127.0.0.1:8080:80`
  - `test_no_open_ports_good`: with none → `No container is reachable from outside. Good.`
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement**, splitting `.Ports` on `, ` and skipping entries with no `->` and entries whose host part is `127.0.0.1` or `[::1]`/`::1`.
- [ ] **Step 4: Run** `tests/run.sh`. Expected: rc 0.
- [ ] **Step 5: Commit** `feat(docker): open ports that bypass the firewall`.

### Task 6: Deploy checks Docker, help, real-Docker smoke test

**Files:**
- Modify: `lib/modules/47-deploy/apps.sh` (`dp_add_app` starts with `docker_need "Add app" "Deploy > Apps > Add app" || return 1`; then, if `dp_compose_version_ok` fails, `ui_msg "Add app" "$DP_REASON - update Docker: Updates"` and return 1)
- Create: `lib/modules/44-docker/help.sh` (`dk_help`, lines ≤ 64 chars)
- Create: `tests/e2e_docker.sh`, run against real Docker the same way as `tests/e2e_deploy.sh`. It starts `nginx:alpine` as `smtest-web` with `-p 0.0.0.0:18081:80` plus a stopped `busybox` container, then checks:
  - `dk_open_ports` shows `smtest-web`
  - `dk_container_items` lists both, running first
  - `dk_to_bytes` handles the real `docker system df` sizes
  - `dk_removable_stopped` includes the busybox container
  - it cleans up its own containers at the end
- Test: `tests/deploy_test.sh`, `tests/docker_test.sh`, `tests/ui_test.sh`

- [ ] **Step 1: Write the failing tests:**
  - in deploy_test, `test_add_app_needs_docker`: docker state `none`, answer `no` → `dp_add_app` returns 1 before asking for a name (ui.log has no `Short name for the app`)
  - in deploy_test, `test_add_app_old_compose`: compose `2.20.0` → ui.log has `update Docker: Updates`
  - in docker_test, `test_help_lines_fit`: every line of `dk_help` output (captured from `ui_text`) is ≤ 64 characters and contains `never deletes`
- [ ] **Step 2: Run** them. Expected: FAIL. The existing Add app tests must keep passing, so give `setup_env` in deploy_test `docker_need() { return 0; }` unless a test overrides it.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `tests/run.sh`, expect rc 0. Then run the e2e:
  `docker run --rm --network host -v /var/run/docker.sock:/var/run/docker.sock -v "$PWD:/src:ro" server-manager-test bash /src/tests/e2e_docker.sh`. Expected: `---- 0 failure(s)`, with no `smtest-` containers left (`docker ps -a --filter name=smtest-` is empty).
- [ ] **Step 5: Commit** `feat(docker): Deploy checks Docker, help, real-Docker smoke test`.
