# Multi-frontend Template Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One app in Deploy can hold several frontends, each public, private or none, and a new template uses it.

**Architecture:** The main frontend stays in today's `APP_*` settings; further ones are `APP_SITE=` lines in the same `app.conf`. Compose labels say which services are frontends. Existing functions work on one frontend after `dp_site_use` loads it into `APP_*` in a subshell.

**Tech Stack:** Bash, Docker Compose 2.24.4+, jq, nginx, React (Vite), FastAPI.

**Spec:** `docs/superpowers/specs/2026-12-31-multi-frontend-template-design.md`

## Global Constraints

- An app without `APP_SITE` lines and labels gives byte-for-byte the same override, routes and messages as today.
- Label: `server-manager.frontend: "<port><health path>"`, e.g. `"8080/api/health"`. Labelled services are named `^[a-z][a-z0-9-]{0,30}$`; others are refused with a reason.
- Settings line: `APP_SITE=<service>|<port>|<mode>|<host>|<ts port>|<local port>|<health path>`.
- A frontend nobody chose a mode for has mode `none`.
- `/api/internal` is served only when `FRONTEND_ACCESS` is exactly `private`; otherwise 404.
- Tunnel alias: main `app-<app>`, others `app-<app>.<service>`.
- Template: folder `repository-template-multi/`, repo `ChaleeLuna/web-app-template-multi`, services `web`, `admin`, `backend`, port 8080, health `/api/health`.
- UI text is simple English, template README Thai, AGENTS.md English. Shell comments as in the files around them.
- Tests: `tests/run.sh [test_name]`; all must pass before each commit. Stubs are in `tests/deploy_test.sh`.

## Review Focus

- Two private frontends chosen in one Create app: they get different Tailscale and local ports (Task 1).
- The same hostname typed for `web` and `admin`: refused (Task 1).
- A mode changed while a deploy waits for the lock: the deploy uses the new mode, not the one it read earlier (Task 3).
- Leaving public while a quick test link runs, or while Cloudflare refuses: no public way in remains, or the mode stays public (Task 4).
- `/api/%69nternal/x`, `/api//internal/x`, `/API/INTERNAL/x`, `/api/x/..%2finternal/x` on a public frontend: 404 (Task 7).

---

### Task 1: Settings for further frontends

**Files:** Create `lib/modules/47-deploy/sites.sh`; modify `config.sh`, `apps.sh` (`_dp_host_free`), `lib/modules/87-website/service.sh` (`_wb_port_user`); test `tests/deploy_test.sh`. Check in `module.sh` how files are loaded and add `sites.sh` if they are listed.

**Interfaces - Produces:**
- `APP_SITES` array of lines in the `APP_SITE` format, without the key; emptied by `dp_app_defaults`, filled by `dp_app_load`, written by `dp_app_save`.
- `dp_valid_site <line>`; `dp_site_list` prints the main frontend, then `APP_SITES`, in that format.
- `dp_site_use <service>` puts one frontend into `APP_*`; 1 when unknown. Only in a subshell, never before `dp_app_save`.
- `dp_site_set <line>` adds or replaces by service in memory (the main service updates `APP_*`); `dp_site_del <service>`.
- `dp_site_alias <service>`.

- [ ] **Step 1: Write failing tests**
  - `test_sites_roundtrip`: save and load with `admin|8080|private||8443|18001|/api/health` gives the same line; `dp_site_list | cut -d'|' -f1` is `web`, `admin`.
  - `test_sites_bad_line_ignored`: bad mode, bad port, service `../x`, a missing field, and a repeat of the main service are dropped.
  - `test_sites_old_conf_unchanged`: saving an app with no sites writes no `APP_SITE`.
  - `test_site_alias`: `web` is `app-shop`, `admin` is `app-shop.admin`.
  - `test_free_port_sees_sites`: skips ports in saved `APP_SITE` lines and in the unsaved `APP_SITES` and `APP_*` in memory.
  - `test_host_free_sees_sites`: refuses a hostname used by another app's site and by another frontend of the same app; allows the frontend its own.
- [ ] **Step 2:** `tests/run.sh test_sites_roundtrip` - FAIL.
- [ ] **Step 3:** Implement. `_wb_port_user` looks at every frontend's Tailscale port.
- [ ] **Step 4:** `tests/run.sh` - all pass.
- [ ] **Step 5:** Commit `feat(deploy): Keep settings for several frontends`.

### Task 2: Labels, override file and routes

**Files:** Modify `sites.sh`, `compose.sh`, `release.sh` (`dp_write_override`), `cloudflare.sh` (`dp_cf_ingress_json`, `dp_cf_disconnect`); test `tests/deploy_test.sh`.

**Interfaces - Produces:**
- `dp_sites_sync <release>`: reads labels from the release's compose JSON. Sets `DP_SITES_HERE` (frontend services in this release), `DP_SITES_NEW`, `DP_SITES_GONE` (space-separated). Updates port and health path from the labels, adds new ones with mode `none` and a free local port, then `dp_app_save`. Removes nothing. 1 + `DP_REASON` on a bad label. With no labels: `DP_SITES_HERE=$APP_SERVICE`, the rest empty, nothing saved.
- `dp_write_override` calls it first and returns its failure; `dp_release_new` and the deploy report that reason.

- [ ] **Step 1: Write failing tests**
  - `test_override_two_frontends`: web public, admin private: both have `ports: !override ["127.0.0.1:<local>:8080"]` and `environment: { FRONTEND_ACCESS: "public" }` / `"private"`; only web is on `server-manager-web`.
  - `test_override_public_site_alias`: a public admin has alias `app-shop.admin`.
  - `test_override_without_labels_unchanged`: equal to text captured from the code before this task, for public with database and for private.
  - `test_override_skips_absent_site`: a saved site that is not in the release is not in the file.
  - `test_sync_new_site_is_none`, `test_sync_gone_site_is_kept_and_named`, `test_sync_refuses_bad_label` (`"abc"`, `"8080"`, `"99999/"`).
  - `test_ingress_lists_public_sites`: routes to `http://app-shop:8080` and `http://app-shop.admin:8080`; private and none are absent.
- [ ] **Step 2:** Run them - FAIL.
- [ ] **Step 3:** Implement. `FRONTEND_ACCESS` is written only for labelled services. Disconnect removes the DNS record of every public frontend.
- [ ] **Step 4:** `tests/run.sh` - all pass.
- [ ] **Step 5:** Commit `feat(deploy): Give each frontend its own port, mode and route`.

### Task 3: Deploy, health, online and rollback

**Files:** Modify `deploy.sh`, `release.sh` (`dp_http_ok`, `dp_health_wait`), `online.sh`, `apps.sh` (`dp_remove_app`); test `tests/deploy_test.sh`.

**Interfaces - Produces:**
- `dp_online` puts every frontend online; tries all, then 1 + `DP_REASON` naming those that failed.
- `dp_offline <mode> <host> <ts_port>` is unchanged and handles one frontend.
- `dp_urls`: one line `<service> <mode> <address>` per frontend. `dp_url` stays the main address, also in the history file.

- [ ] **Step 1: Write failing tests**
  - `test_health_asks_every_frontend`: admin answers 500: fails, `DP_BAD_SERVICE=admin`, and the reason names its port and path.
  - `test_deploy_new_frontend_stays_offline`: Telegram names `admin` and says where to choose a mode; no `tailscale` or DNS call for it.
  - `test_deploy_gone_frontend_goes_offline_after_health`: its `tailscale serve ... off` comes after `compose up` in `all.log`, and its line leaves `app.conf`.
  - `test_deploy_failed_keeps_gone_frontend`: after a rollback its line and address are still there.
  - `test_deploy_reads_mode_under_lock`: `app.conf` changed between `dp_deploy`'s load and `_dp_deploy_run`: the override has the new mode.
  - `test_deploy_message_lists_addresses`: two frontends give both lines; one frontend gives today's exact message.
  - `test_rollback_older_release_without_admin`: succeeds, does not ask admin's port, keeps admin's line.
  - `test_remove_app_takes_all_offline`.
- [ ] **Step 2:** Run them - FAIL.
- [ ] **Step 3:** Implement. `_dp_deploy_run` and `_dp_rollback_run` load `app.conf` again first. Rollback calls `dp_online` when the app has further frontends.
- [ ] **Step 4:** `tests/run.sh` - all pass.
- [ ] **Step 5:** Commit `feat(deploy): Deploy and check every frontend together`.

### Task 4: Change a mode safely

**Files:** Modify `sites.sh`; test `tests/deploy_test.sh`.

**Interfaces - Produces:** `dp_site_change_mode <app> <service> <mode> <host> <ts_port>`; 0, or 1 + `DP_REASON`. Runs under `_dp_locked`, so the reason must also reach the caller from that subshell (use a file).

Order, for an app whose release has labels:
1. Load `app.conf`; save this frontend as `none`; stop the quick test link when leaving public; `dp_offline` the old address. Failure: save the old mode again, `dp_online`, return 1.
2. Save the new mode with an empty address kept aside, write the override, `dp_up`, `dp_health_wait`. Failure: save `none`, write the override, `dp_up`, return 1.
3. Save the address, `dp_online`.

Never deployed: only save. An app without labels keeps today's flow in `dp_edit_app`.

- [ ] **Step 1: Write failing tests**
  - `test_mode_private_to_public_order`: in `all.log`: `tailscale serve ... off`, then `compose up`, then the Cloudflare PUT.
  - `test_mode_cloudflare_refuses_keeps_public`: saved mode is still `public`; no `compose up`.
  - `test_mode_restart_fails_stays_offline`: saved mode `none`; no DNS or serve call after the failure.
  - `test_mode_leaving_public_stops_quick_link`.
  - `test_mode_other_frontend_untouched`: changing admin leaves web's settings and address alone.
- [ ] **Step 2:** Run them - FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `tests/run.sh` - all pass.
- [ ] **Step 5:** Commit `feat(deploy): Restart a frontend before its new address opens`.

### Task 5: Screens

**Files:** Modify `config.sh`, `create.sh`, `apps.sh`, `cloudflare.sh` (`dp_quick_start`), `menu.sh`, `pick.sh`; test `tests/deploy_test.sh`, `tests/template_test.sh`.

**Interfaces - Produces:**
- `DP_TEMPLATES` gains `multi|ChaleeLuna/web-app-template-multi|Several React sites + Python FastAPI`.
- `dp_template_fill <template repo>`: sets the main `APP_*` and `APP_SITES` for that template (`frontend`, or `web` and `admin`).
- `_dp_pick_site <title> [public]`: prints a service; no question when only one fits; 1 when none fits.
- `_dp_ask_modes`: `_dp_ask_mode` once per frontend, with `<app> - <service>` in the text when there are several; the default hostname of a further frontend is `<service>-<app>`.
- `dp_quick_start <app> [service]`.

- [ ] **Step 1: Write failing tests**
  - `test_create_multi_asks_each_mode`: web public, admin private: both saved, different ports, summary shows both.
  - `test_create_single_template_same_questions`: the questions in `ui.log` equal today's.
  - `test_create_multi_private_needs_tailnet`: also refused when only admin is private.
  - `test_add_from_template_asks_kind_without_token`, `test_add_from_template_knows_kind_with_token` (from `DP_GH_FROM`).
  - `test_edit_mode_picks_frontend`: calls `dp_site_change_mode` for the chosen one only.
  - `test_quick_link_picks_public_frontend`: the URL is `http://app-shop.admin:8080`; a private one is not offered.
  - `test_create_app_offers_both` in `template_test.sh` also expects the new repo.
- [ ] **Step 2:** Run them - FAIL.
- [ ] **Step 3:** Implement. `dp_reachable` checks every frontend that has an `https://` address.
- [ ] **Step 4:** `tests/run.sh` - all pass.
- [ ] **Step 5:** Commit `feat(deploy): Choose public or private for each frontend`.

### Task 6: Status, website, backup and help

**Files:** Modify `status.sh`, `menu.sh` (`dp_app_line`), `help.sh`, `lib/modules/87-website/data.sh` (`wb_t_apps`), `web/app.js`, `lib/modules/48-backup/restore.sh` (`sb_todo_text`); test `tests/deploy_test.sh` and the website and backup test files.

**Interfaces - Consumes:** `dp_urls`, `dp_site_list`. **Produces:** `apps[].sites = [{service, mode, url}]` in the website data, only when there are several; `mode` and `url` stay the main frontend's.

- [ ] **Step 1: Write failing tests**
  - `test_status_lists_frontends`; `test_state_down_when_admin_missing`: a frontend of the current release with no container makes the app `down`.
  - Website: two frontends give `sites` with both; one gives none.
  - Backup: a private `APP_SITE` line alone brings the Tailscale line into the to-do list.
- [ ] **Step 2:** Run them - FAIL.
- [ ] **Step 3:** Implement. On the website each `https://` address gets its own button, with the service name and `WHO[mode]`, using the URL check already there. Help gets a short section on modes, new frontends and `/api/internal/`.
- [ ] **Step 4:** `tests/run.sh` - all pass.
- [ ] **Step 5:** Commit `feat(website): Show every frontend of an app`.

### Task 7: The template

**Files:** Create `repository-template-multi/` from `repository-template/`: `frontend/` becomes `frontends/web/` and `frontends/admin/`. Modify `tests/template_test.sh`; create `tests/template_no_backend.sh`.

**Interfaces - Produces:** `GET /api/internal/hello` returns `{"message":"internal"}`; `admin` shows it, `web` does not call it.

- [ ] **Step 1: Write failing tests**
  - `backend/tests`: the internal route answers 200, and every internal route comes from one router with prefix `/api/internal`.
  - `scripts/check.sh`, `run_stack`: with `web` as public and `admin` as private, `admin` gets 200 on `/api/internal/hello`; `web` gets 404 on it and on the four spellings in Review Focus; with the variable removed, 404. Send paths unchanged (`curl --path-as-is`).
  - `scripts/check.sh`, `rules`: every folder in `frontends/` has a service with the label, and the other way round.
  - `tests/template_no_backend.sh`: copies the template, does the README's "no backend" steps, runs `scripts/check.sh --fast`; exit 0.
  - `template_test.sh`: these equal `repository-template`: `.gitignore`, `.env.example`, `CLAUDE.md`, `.github/workflows`, `backend/CLAUDE.md`, `backend/Dockerfile`, `backend/start.sh`, `backend/uv.lock`, `backend/app/db.py`; and `nginx` is the same in `web` and `admin`.
- [ ] **Step 2:** `repository-template-multi/scripts/check.sh --fast` - FAIL on the internal route.
- [ ] **Step 3:** Implement. nginx reads `/etc/nginx/templates/default.conf.template`; the Dockerfile sets `ENV FRONTEND_ACCESS=none NGINX_ENVSUBST_FILTER=^FRONTEND_ACCESS$`:

```nginx
map "${FRONTEND_ACCESS}" $internal_open { default 0; private 1; }
# in server {}; a regex location wins over the plain /api/ one
location ~* ^/api/internal(/|$) {
    if ($internal_open = 0) { return 404; }
    # then the same proxy lines as /api/
}
```

  Development: ports 5173 and 5174. Dependabot: `/frontends/*`. `check.sh` works on every folder in `frontends/` and skips the backend parts when `backend/` is absent.
- [ ] **Step 4:** README (Thai) and AGENTS.md: the map, adding a frontend, removing the backend, choosing modes, internal routes and that they are not a login. CHANGELOG starts at 1.0.0.
- [ ] **Step 5:** `scripts/check.sh`, `tests/template_no_backend.sh` and `tests/run.sh` - exit 0.
- [ ] **Step 6:** Commit `feat(template): Add a template with several frontends`.

### Task 8: End to end, CI and docs

**Files:** Create `tests/e2e_multi.sh` (from `e2e_template.sh`, real Docker); modify `.github/workflows/template.yml`, `.github/dependabot.yml`, `lib/modules/90-update/selfupdate.sh` (`selfupdate_foreign_entry`), `tests/selfupdate_test.sh`, `docs/repository-template.md`.

- [ ] **Step 1:** Add `repository-template-multi` to the accepted folders in `selfupdate_test.sh`; run it - FAIL; add it to `selfupdate_foreign_entry` - PASS.
- [ ] **Step 2:** Write `e2e_multi.sh`, with Cloudflare and Tailscale stubbed. Checks: first deploy has web and admin healthy; web 404 and admin 200 on the internal route; after `dp_site_change_mode` of admin to public, 404 on admin too; a third frontend pushed later is `none`; a broken admin rolls back both.
- [ ] **Step 3:** Run `e2e_multi.sh`, then `e2e_template.sh` for both old templates - `0 failure(s)` each.
- [ ] **Step 4:** Add the template to the CI matrix and paths, a CI step for `template_no_backend.sh`, and the Dependabot folders. Update `docs/repository-template.md`: table, shared files, contract, publish commands.
- [ ] **Step 5:** `tests/run.sh` - all pass. Commit `test(template): Check several frontends with real Docker`.
- [ ] **Step 6:** Ask the owner before creating and publishing `web-app-template-multi`. It must exist before a release offers it in Create app.
