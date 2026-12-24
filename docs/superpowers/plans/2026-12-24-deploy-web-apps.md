# Deploy Menu (web apps from GitHub) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A "Deploy" main-menu module. On a push, a self-hosted GitHub runner calls
`server-manager.sh --deploy <app>`. server-manager then:

- copies the checkout into a release folder
- builds and starts `docker-compose.prod.yml` with its own override file
- checks health, and rolls back if the check fails
- puts the app online through Cloudflare Tunnel (public) or `tailscale serve` (private)
- reports to Telegram

**Architecture:**

- New module `lib/modules/47-deploy/`, split by responsibility:
  - config + names
  - compose override + checks
  - Cloudflare API
  - Tailscale
  - "online" glue
  - releases + health
  - deploy / rollback
  - runner
  - app flows
  - menus
- All external commands go through real command names, so tests can replace them
  with bash functions, as `db_test.sh` does: `docker`, `curl`, `git`, `tailscale`,
  `ss`, `systemctl`, `useradd`, `visudo`, `runuser`.
- Telegram goes through `db_notify` from the Database module.
- PostgreSQL links go through `db_create_user`, `db_need_running` and `db_drop_db`.

**Tech Stack:**

- bash 4+, with `lib/ui.sh` (whiptail/dialog/plain).
- Docker and the compose plugin (2.24 or newer, for `!reset`).
- `jq`, `curl`, `git`, `tar`, `flock`, `timeout`.
- Cloudflare API v4, `cloudflare/cloudflared:latest`, Tailscale CLI, `actions/runner`.
- Tests are plain bash in the Docker test image (`tests/run.sh`).

**Spec:** `docs/superpowers/specs/2026-12-24-deploy-web-apps-design.md`

## Global Constraints

- **Branch:** `deploy-web-apps`. Never commit this plan's work on main.
- **UI:** English. Fixed menus use `UI_NOTAGS=1` and "<Item> - <what it does>", at
  most 62 characters (`tests/ui_test.sh` checks this). App pickers keep their tags.
- **Module:** `lib/modules/47-deploy/`,
  `register_module "Deploy" "web apps from GitHub, online via Cloudflare or Tailscale" dp_menu`.
  Every function uses the prefix `dp_`.
- **Paths:**
  - App config: `$CONF_DIR/apps/<app>/{app.conf,.env,compose.server.yml}`.
  - Releases: `/srv/apps/<app>/releases/<yyyymmdd-HHMMSS>-<sha7>/` and the
    `/srv/apps/<app>/current` symlink.
  - Runner: `/opt/actions-runner/<app>`.
  - Cloudflare: `$CONF_DIR/cloudflare.conf` and `$CONF_DIR/cloudflared/{compose.yml,tunnel.env}`.
  - State: `$STATE_DIR/deploy-history.log` and `$STATE_DIR/deploy-<app>.log`.
  - Sudo rule: `/etc/sudoers.d/server-manager-deploy`.
- **Names and settings:**
  - Docker network `server-manager-web` (external). Containers
    `server-manager-cloudflared` and `server-manager-quick-<app>`.
  - Compose project `sm-<app>`. Network alias `app-<app>`.
  - Tunnel `server-manager-<hostname>`. Runner user `gh-runner` (home `/var/lib/gh-runner`).
  - Runner label `sm-<app>`. Runner name `<hostname>-<app>`.
- **Limits:**
  - Keep 5 releases; the live one and the one before it are never trimmed.
  - Build limit 1200 s.
  - Start and health limit 120 s (`DP_WAIT`, for tests), polling every 3 s.
  - The deploy lock waits up to 900 s.
  - `APP_LOCAL_PORT` starts at 18000. `APP_TS_PORT` starts at 8443.
  - The health check passes on HTTP codes 200–499.
- **Validation:**
  - App `^[a-z][a-z0-9-]{0,30}$`, repo `^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$`,
    branch `^[A-Za-z0-9._/-]+$`.
  - Hostname: lowercase labels, it must end in a zone the token sees, and only one
    app may use it.
- **Secrets:**
  - Files with mode 600: `app.conf`, `.env`, `cloudflare.conf`, `tunnel.env`.
  - The Cloudflare token never goes in argv: curl reads the header from
    `--header @<(…)`.
  - Every text leaving a deploy (stdout, `deploy-<app>.log`, Telegram) goes through
    `dp_mask`, which replaces each `.env` value of 6 or more characters with `***`.
- **Telegram texts (exact):**
  - `Deploy OK: <app> <sha7> (<branch>) - <url>`
  - `Deploy FAILED: <app> <sha7> - <reason> - rolled back to <prev7>`
  - `... - rollback to <prev7> also FAILED`
  - `Deploy FAILED: <app> <sha7> - <reason> (first deploy, nothing to roll back to)`
  - `Deploy FAILED: <app> <sha7> - build failed - still running <prev7>`
  - `Rollback OK: <app> to <sha7>`, `Rollback FAILED: <app> to <sha7> - <reason>`
  - `App added: <app>`, `App removed: <app>`, `Quick test link for <app>: <url>`
- **Commits:** every change is logged with `log`. Commits are made by path and end
  with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Work ends at
  commits; no release.

## Review Focus

These are the cases the spec implies but no other test covers. Each line names
the test that pins it and the task that owns it.

1. **Two pushes in quick succession:** the second deploy waits for the first, then
   runs. Test `test_deploy_lock_waits` (Task 7).
2. **A compose error that prints a `.env` value** (for example a bad
   `DATABASE_URL` echoed by the app): stdout, the log and Telegram show `***`.
   Test `test_deploy_masks_secrets` (Task 7).
3. **`--deploy` with an evil name through the sudo wildcard** (`../x`, `a b`,
   `Shop`): refused before any path is built. Test `test_deploy_rejects_bad_name`
   (Task 7).
4. **Remove a public app after the Cloudflare token was revoked:** local removal
   still finishes, and a message says the DNS record and route are left in
   Cloudflare. Test `test_remove_app_survives_cf_error` (Task 9).
5. **A DNS name that already exists and points elsewhere:** refused and never
   overwritten. Test `test_dns_refuses_foreign_record` (Task 3).

---

### Task 1: Module skeleton, settings, names, masking, test harness

**Files:**
- Create: `lib/modules/47-deploy/module.sh`, which holds the `source_module_files`
  call, `register_module`, and a placeholder `dp_menu() { ui_msg "Deploy" "Coming soon"; }`
  (replaced in Task 10).
- Create: `lib/modules/47-deploy/config.sh`.
- Create: `tests/deploy_test.sh`.
- Modify: `tests/Dockerfile`, to add `jq git` to the apt install line.

**Interfaces:**
- Produces (`config.sh`):
  - **Paths and constants:**
    - `DP_APPS_DIR="$CONF_DIR/apps"`, `DP_SRV=/srv/apps`, `DP_RUNNER_DIR=/opt/actions-runner`
    - `DP_RUNNER_USER=gh-runner`, `DP_RUNNER_HOME=/var/lib/gh-runner`
    - `DP_SUDOERS=/etc/sudoers.d/server-manager-deploy`, `DP_WEB_NET=server-manager-web`
    - `DP_CF_CONF="$CONF_DIR/cloudflare.conf"`, `DP_CFD_DIR="$CONF_DIR/cloudflared"`,
      `DP_CFD_CT=server-manager-cloudflared`
    - `DP_HISTORY="$STATE_DIR/deploy-history.log"`
    - `DP_KEEP=5`, `DP_BUILD_TIMEOUT=1200`, `DP_WAIT=120`, `DP_POLL=3`
  - **Settings keys:** `APP_KEYS=(APP_REPO APP_BRANCH APP_COMPOSE APP_SERVICE APP_PORT
    APP_MODE APP_HOST APP_TS_PORT APP_LOCAL_PORT APP_HEALTH_PATH APP_DB)`. Defaults:
    branch `main`, compose `docker-compose.prod.yml`, mode `none`, health path `/`,
    the rest empty.
  - **Validators** (each returns 0 or 1):
    - `dp_valid_app`, `dp_valid_repo`, `dp_valid_branch`
    - `dp_valid_host`: `^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$`
    - `dp_valid_port`: 1–65535
    - `dp_valid_path`: `^/[A-Za-z0-9._~/?=&%-]*$`
  - **App settings:**
    - `dp_app_dir <app>` prints the app's folder.
    - `dp_app_load <app>` sets `APP_NAME` and the defaults, then reads only known
      keys whose values pass their validator. It returns 1 when the name is invalid
      or `app.conf` is missing.
    - `dp_app_save` writes `app.conf` for `APP_NAME` with mode 600 and the folder
      with mode 700.
    - `dp_list_apps` prints the names of folders that hold an `app.conf`, sorted.
  - **Ports and names:**
    - `dp_free_port <start>` prints the first port ≥ start that `ss -ltnH "sport = :$p"`
      shows as unused and no `app.conf` uses as `APP_LOCAL_PORT` or `APP_TS_PORT`.
    - `dp_db_name <app>` prints the app name with `-` turned into `_`.
  - **Masking and tools:**
    - `dp_mask <app>` is a stdin→stdout filter. It does **literal** (not regex)
      replacement of each `.env` value of 6 or more characters with `***`, using awk
      `index`/`substr`. It strips optional quotes around values.
    - `dp_need_jq` returns 0 when `jq` exists; otherwise it runs
      `apt-get install -y jq` under `run_visible` and returns that result.
- Produces (`tests/deploy_test.sh`):
  - `setup_env` follows `db_test.sh`. It sources the shared libraries, 12-alerts,
    `20-users/users.sh`, `45-database/*.sh` and `47-deploy/*.sh`, then resets every
    `DP_*`/`DB_*` path under `$T`.
  - It stubs these commands. Each one logs to `$T/<cmd>.log` and `$T/all.log`, then
    calls `_<cmd>_reply "$@"`, which tests can redefine (default: print nothing,
    return 0): `docker`, `curl`, `git`, `tailscale`, `systemctl`, `useradd`,
    `visudo`, `runuser`.
  - It also stubs `ss` (reads `$T/ss.<port>`), `alert_event` (appends to
    `$T/tg.log`), `tg_load` (returns 0), and the `ui_*` functions answered from
    `ANSWERS`, all copied from `db_test.sh`.

- [ ] **Step 1: Write the failing tests**

```bash
test_name_rules() {
    assert_true  ok    dp_valid_app shop-web
    assert_false digit dp_valid_app 1shop
    assert_false caps  dp_valid_app Shop
    assert_false dots  dp_valid_app ../x
    assert_false space dp_valid_app "a b"
    assert_true  repo  dp_valid_repo ChaleeLuna/shop.web
    assert_false repo2 dp_valid_repo "a/b/c"
    assert_true  host  dp_valid_host shop.example.com
    assert_false host2 dp_valid_host Shop.example.com
    assert_false host3 dp_valid_host example
}
test_app_settings_roundtrip() {
    APP_NAME=shop; dp_app_load shop || true
    APP_NAME=shop APP_REPO=me/shop APP_SERVICE=web APP_PORT=3000 APP_MODE=public APP_HOST=shop.example.com
    dp_app_save
    APP_PORT=1; dp_app_load shop
    assert_eq 3000 "$APP_PORT" "port"; assert_eq main "$APP_BRANCH" "default branch"
    assert_eq 600 "$(stat -c %a "$DP_APPS_DIR/shop/app.conf")" "mode"
}
test_app_settings_ignore_bad_values() {
    mkdir -p "$DP_APPS_DIR/shop"; printf 'APP_PORT=99999\nAPP_MODE=evil\nAPP_REPO=a;b/c\n' >"$DP_APPS_DIR/shop/app.conf"
    dp_app_load shop
    assert_eq "" "$APP_PORT" "bad port"; assert_eq none "$APP_MODE" "bad mode"; assert_eq "" "$APP_REPO" "bad repo"
}
test_free_port_skips_used_and_taken() {
    echo LISTEN >"$T/ss.18000"
    mkdir -p "$DP_APPS_DIR/a"; echo APP_LOCAL_PORT=18001 >"$DP_APPS_DIR/a/app.conf"
    assert_eq 18002 "$(dp_free_port 18000)" "skips listening and app ports"
}
test_mask_replaces_env_values_literally() {
    mkdir -p "$DP_APPS_DIR/shop"; printf 'DATABASE_URL="postgresql://u:p4ss.w*rd@h/d"\nSHORT=abc\n' >"$DP_APPS_DIR/shop/.env"
    assert_eq "url=*** short=abc" "$(echo 'url=postgresql://u:p4ss.w*rd@h/d short=abc' | dp_mask shop)" "masked"
}
test_db_name() { assert_eq shop_web "$(dp_db_name shop-web)" "dash to underscore"; }
```

- [ ] **Step 2: Run them and watch them fail**
  - Run: `tests/run.sh`
  - Expected: the `deploy_test.sh` tests FAIL with "command not found" for `dp_*`.
    The other suites pass.
- [ ] **Step 3: Implement `module.sh` and `config.sh` as the Interfaces block says,
  and add `jq git` to `tests/Dockerfile`.**
- [ ] **Step 4: Run the suites**
  - Run: `tests/run.sh`
  - Expected: all suites pass, with the new deploy tests at 6/6.
- [ ] **Step 5: Commit**
  ```bash
  git commit -m "feat(deploy): module skeleton, app settings, names, masking" -- lib/modules/47-deploy tests/deploy_test.sh tests/Dockerfile
  ```

### Task 2: Compose override and compose checks

**Files:**
- Create: `lib/modules/47-deploy/compose.sh`.
- Test: `tests/deploy_test.sh`.

**Interfaces:**
- Consumes (Task 1): `APP_*`, `dp_app_dir`, `DP_WEB_NET`, `DB_NET` (from 45-database).
- Produces:
  - `dp_override_text <service...>` prints YAML for the loaded app. The arguments
    are every service of the repo compose.
    - `APP_SERVICE` gets `ports: !reset ["127.0.0.1:<APP_LOCAL_PORT>:<APP_PORT>"]`.
    - In public mode it also gets `networks: {default: {}, server-manager-web: {aliases: [app-<app>]}}`.
    - When `APP_DB` is set, every service gets the `server-manager-db` network, plus
      `default`. The networks of one service are merged into one block.
    - A top-level `networks:` lists each external network used, with `external: true`.
  - `dp_compose <rel> <args...>` runs
    `docker compose -p sm-<app> --project-directory <rel> -f <rel>/<APP_COMPOSE> -f <appdir>/compose.server.yml <args...>`.
  - `dp_compose_version_ok` checks that `docker compose version --short` is 2.24 or
    newer. Otherwise it sets `DP_REASON="docker compose 2.24 or newer is needed (have <v>)"`.
  - `dp_services <rel>` prints the services of the repo compose alone:
    `docker compose -f <rel>/<APP_COMPOSE> config --services`.
  - `dp_check_compose <rel>`:
    - It reads `dp_compose <rel> config --format json` with jq.
    - It returns 1 with `DP_REASON` set when:
      - `APP_SERVICE` is missing: "service <s> is not in <compose>".
      - any port has a `host_ip` other than `127.0.0.1` or `::1`: "service <s>
        publishes port <p> to the outside - remove it or bind it to 127.0.0.1".
      - any service has `network_mode: host`: "service <s> uses network_mode: host".
    - It prints `WARNING: <s> mounts <src> from the release folder - it starts empty
      on every deploy; use a named volume or an absolute path` for each bind source
      under `<rel>/`, and still returns 0.
  - `dp_ensure_networks` runs `docker network create` for `server-manager-web`, and
    for `server-manager-db` when `APP_DB` is set, if they are missing.

- [ ] **Step 1: Write the failing tests**

```bash
_app() { APP_NAME=shop APP_REPO=me/shop APP_SERVICE=web APP_PORT=3000 APP_LOCAL_PORT=18000 APP_MODE=$1 APP_DB=${2:-} APP_COMPOSE=docker-compose.prod.yml; }
test_override_private() {
    _app private; local y; y=$(dp_override_text web worker)
    assert_contains "$y" 'ports: !reset ["127.0.0.1:18000:3000"]' "local port only"
    assert_not_contains "$y" server-manager-web "no web net"; assert_not_contains "$y" worker "worker untouched"
}
test_override_public_with_db() {
    _app public shop; local y; y=$(dp_override_text web worker)
    assert_contains "$y" "app-shop" "alias"; assert_contains "$y" "default: {}" "keeps default"
    assert_eq 2 "$(grep -c 'server-manager-db' <<<"$(sed -n '/^services:/,/^networks:/p' <<<"$y")")" "db net on both services"
    assert_contains "$y" "external: true" "external nets"
}
test_check_refuses_public_port() {
    _app private
    _docker_reply() { [[ $* == *"config --format json"* ]] && echo '{"services":{"web":{"ports":[{"target":3000,"published":"18000","host_ip":"127.0.0.1"}]},"db":{"ports":[{"target":5432,"published":"5432","host_ip":""}]}}}'; return 0; }
    assert_false refused dp_check_compose /rel
    assert_contains "$DP_REASON" "service db publishes port 5432" "reason"
}
test_check_refuses_host_network() {
    _app private
    _docker_reply() { [[ $* == *"config --format json"* ]] && echo '{"services":{"web":{"network_mode":"host"}}}'; return 0; }
    assert_false refused dp_check_compose /rel; assert_contains "$DP_REASON" "network_mode: host" "reason"
}
test_check_missing_service() {
    _app private
    _docker_reply() { [[ $* == *"config --format json"* ]] && echo '{"services":{"api":{}}}'; return 0; }
    assert_false refused dp_check_compose /rel; assert_contains "$DP_REASON" "service web is not in" "reason"
}
test_check_warns_relative_bind() {
    _app private
    _docker_reply() { [[ $* == *"config --format json"* ]] && echo '{"services":{"web":{"volumes":[{"type":"bind","source":"/rel/data","target":"/data"}]}}}'; return 0; }
    local out; out=$(dp_check_compose /rel); assert_eq 0 $? "still ok"
    assert_contains "$out" "WARNING: web mounts /rel/data" "warned"
}
test_compose_version_floor() {
    _docker_reply() { [[ $* == *"version --short"* ]] && echo 2.20.2; return 0; }
    assert_false old dp_compose_version_ok
    _docker_reply() { [[ $* == *"version --short"* ]] && echo 2.24.6; return 0; }
    assert_true new dp_compose_version_ok
}
```

- [ ] **Step 2: Run and watch them fail**
  - Run: `tests/run.sh`
  - Expected: the 7 new tests FAIL with "dp_override_text: command not found" or
    similar.
- [ ] **Step 3: Implement `compose.sh` as the Interfaces block says.**
- [ ] **Step 4: Run the suites**
  - Run: `tests/run.sh`
  - Expected: all suites pass.
- [ ] **Step 5: Commit**
  ```bash
  git commit -m "feat(deploy): compose override and safety checks" -- lib/modules/47-deploy/compose.sh tests/deploy_test.sh
  ```

### Task 3: Cloudflare (API, tunnel, routes, DNS, quick link)

**Files:**
- Create: `lib/modules/47-deploy/cloudflare.sh`.
- Test: `tests/deploy_test.sh`.

**Interfaces:**
- Consumes: `dp_list_apps`, `dp_app_load`, `dp_need_jq`, `DP_*` (Task 1); `db_notify`.
- Produces:
  - **Settings and API calls:**
    - `DP_CF_API=https://api.cloudflare.com/client/v4`, and
      `CF_KEYS=(CF_TOKEN CF_ACCOUNT CF_TUNNEL_ID CF_TUNNEL_NAME)`.
    - `dp_cf_load` and `dp_cf_save` read and write the conf with mode 600.
      `dp_cf_ready` checks that `CF_TOKEN` and `CF_TUNNEL_ID` are set.
    - `dp_cf_api <METHOD> <path> [json]`:
      - It runs `curl -sS -X M --header @<(printf 'Authorization: Bearer %s\n' "$CF_TOKEN") -H 'Content-Type: application/json' [--data @-] "$DP_CF_API<path>"`
        and prints the body.
      - It returns 0 only when `.success == true`. Otherwise it sets `DP_CF_ERROR`
        to `.errors[0].message`, or "no answer from Cloudflare".
      - It retries once when curl fails (exit code not 0).
  - **Zones:**
    - `dp_cf_zones` prints `<id> <name>` lines from `GET /zones?per_page=50`.
    - `dp_cf_zone_for <host>` prints the id of the zone with the longest name that
      `<host>` ends in (`.<zone>` or equal). It returns 1 when no zone matches.
  - **Connect:** `dp_cf_connect <api-token>`:
    1. Check the token with `GET /user/tokens/verify`.
    2. Read the zones. None means a "the token sees no domain" error.
       `CF_ACCOUNT=.result[0].account.id` of the first zone.
    3. Find the tunnel with
       `GET /accounts/{acc}/cfd_tunnel?name=server-manager-<hostname>&is_deleted=false`,
       or create it with `POST` (`{"name":…,"config_src":"cloudflare"}`).
    4. Get the run token with `GET …/cfd_tunnel/{id}/token`. Write it to
       `$DP_CFD_DIR/tunnel.env` (mode 600) as `TUNNEL_TOKEN=…`.
    5. Write `compose.yml` with `dp_cfd_compose_text`, ensure `server-manager-web`
       exists, then run `docker compose … up -d`.
    6. Save the conf.
    - It writes `cloudflare.conf.new` and moves it into place only at the end, so a
      failure keeps the old conf.
  - **cloudflared compose:** `dp_cfd_compose_text` prints a compose file with
    container `server-manager-cloudflared`, image `cloudflare/cloudflared:latest`,
    `command: tunnel --no-autoupdate run`, `env_file: tunnel.env`,
    `restart: unless-stopped`, and the external network `server-manager-web`.
  - **Routes:**
    - `dp_cf_ingress_json` prints
      `{"config":{"ingress":[{"hostname":H,"service":"http://app-<app>:<port>"}…,{"service":"http_status:404"}]}}`
      for every app with `APP_MODE=public` and a non-empty `APP_HOST`, in
      `dp_list_apps` order.
    - `dp_cf_apply_ingress` sends that JSON with
      `PUT /accounts/{acc}/cfd_tunnel/{id}/configurations`.
  - **DNS:**
    - `dp_cf_dns_add <host>` looks the name up with `GET /zones/{z}/dns_records?name=<host>`:
      - no record: `POST` a proxied CNAME to `<CF_TUNNEL_ID>.cfargotunnel.com`
      - a record with that content: OK
      - anything else: return 1 with `DP_CF_ERROR="a DNS record for <host> already exists and points elsewhere - not changed"`
    - `dp_cf_dns_del <host>` deletes the record only if its content is
      `<CF_TUNNEL_ID>.cfargotunnel.com`.
  - **Quick test link:**
    - `dp_quick_start <app>` runs
      `docker rm -f server-manager-quick-<app>`, then
      `docker run -d --name server-manager-quick-<app> --network server-manager-web cloudflare/cloudflared:latest tunnel --no-autoupdate --url http://app-<app>:<APP_PORT>`.
    - It then polls `docker logs` every 2 s for up to 30 s, looking for
      `https://[a-z0-9-]+\.trycloudflare\.com`, and prints the URL. It returns 1
      when none appears.
    - `dp_quick_stop <app>` removes the container.
  - **Disconnect:** `dp_cf_disconnect <delete_tunnel:yes|no>` runs:
    1. `dp_cf_dns_del` for every public app
    2. `docker compose down` for cloudflared
    3. `DELETE …/cfd_tunnel/{id}` when the argument is yes
    4. remove the conf and `$DP_CFD_DIR`

- [ ] **Step 1: Write the failing tests.** The curl stub `_curl_reply` matches on the
  URL path and the method in `$*`, and prints a JSON body.

```bash
test_cf_token_not_in_argv() {
    CF_TOKEN=secret123456; _curl_reply() { echo '{"success":true,"result":[]}'; }
    dp_cf_api GET /zones >/dev/null
    assert_not_contains "$(cat "$T/curl.log")" secret123456 "token not in argv"
}
test_cf_api_error_message() {
    _curl_reply() { echo '{"success":false,"errors":[{"message":"Invalid API Token"}]}'; }
    assert_false fails dp_cf_api GET /zones; assert_eq "Invalid API Token" "$DP_CF_ERROR" "error"
}
test_cf_zone_for_longest_match() {
    _curl_reply() { echo '{"success":true,"result":[{"id":"z1","name":"example.com"},{"id":"z2","name":"app.example.com"}]}'; }
    assert_eq z2 "$(dp_cf_zone_for a.app.example.com)" "longest"; assert_eq z1 "$(dp_cf_zone_for example.com)" "apex"
    assert_false none dp_cf_zone_for example.org
}
test_cf_connect_bad_token_keeps_old_conf() {
    printf 'CF_TOKEN=old\nCF_TUNNEL_ID=t1\n' >"$DP_CF_CONF"
    _curl_reply() { echo '{"success":false,"errors":[{"message":"Invalid API Token"}]}'; }
    assert_false fails dp_cf_connect newtoken
    assert_contains "$(cat "$DP_CF_CONF")" CF_TOKEN=old "old conf kept"
}
test_cf_ingress_lists_public_apps_only() {
    _mkapp a public a.example.com 3000; _mkapp b private "" 4000; _mkapp c public c.example.com 80
    local j; j=$(dp_cf_ingress_json)
    assert_eq '["a.example.com","c.example.com"]' "$(jq -c '[.config.ingress[].hostname|select(.)]' <<<"$j")" "hosts"
    assert_eq "http://app-a:3000" "$(jq -r '.config.ingress[0].service' <<<"$j")" "service"
    assert_eq "http_status:404" "$(jq -r '.config.ingress[-1].service' <<<"$j")" "catch-all"
}
test_dns_refuses_foreign_record() {
    CF_TUNNEL_ID=t1
    _curl_reply() { case $* in *zones\?*) echo '{"success":true,"result":[{"id":"z1","name":"example.com"}]}';;
        *dns_records\?name*) echo '{"success":true,"result":[{"id":"r1","content":"1.2.3.4"}]}';;
        *) echo '{"success":true,"result":{}}';; esac; }
    assert_false refused dp_cf_dns_add shop.example.com
    assert_not_contains "$(cat "$T/curl.log")" "-X POST" "no create"; assert_not_contains "$(cat "$T/curl.log")" "-X PUT" "no overwrite"
}
test_dns_del_only_ours() {
    CF_TUNNEL_ID=t1
    _curl_reply() { case $* in *zones\?*) echo '{"success":true,"result":[{"id":"z1","name":"example.com"}]}';;
        *dns_records\?name*) echo '{"success":true,"result":[{"id":"r1","content":"other.cfargotunnel.com"}]}';;
        *) echo '{"success":true,"result":{}}';; esac; }
    dp_cf_dns_del shop.example.com
    assert_not_contains "$(cat "$T/curl.log")" "-X DELETE" "foreign record kept"
}
test_quick_link_reads_url() {
    _mkapp shop public "" 3000; dp_app_load shop
    _docker_reply() { [[ $1 == logs ]] && echo "INF |  https://blue-cat-12.trycloudflare.com  |"; return 0; }
    assert_eq https://blue-cat-12.trycloudflare.com "$(dp_quick_start shop)" "url"
}
```
  - `_mkapp <name> <mode> <host> <port>` is a test helper that writes an
    `app.conf`. Add it to the harness.
- [ ] **Step 2: Run and watch them fail**
  - Run: `tests/run.sh`
  - Expected: the 8 new tests FAIL.
- [ ] **Step 3: Implement `cloudflare.sh` as the Interfaces block says.**
- [ ] **Step 4: Run the suites**
  - Run: `tests/run.sh`
  - Expected: all suites pass.
- [ ] **Step 5: Commit**
  ```bash
  git commit -m "feat(deploy): Cloudflare tunnel, routes, DNS, quick test link" -- lib/modules/47-deploy/cloudflare.sh tests/deploy_test.sh
  ```

### Task 4: Tailscale

**Files:**
- Create: `lib/modules/47-deploy/tailscale.sh`.
- Test: `tests/deploy_test.sh`.

**Interfaces:**
- Produces:
  - `dp_ts_installed` is `command -v tailscale`.
  - `dp_ts_install` asks with `ui_yesno`, then runs
    `run_visible "Tailscale" bash -c 'curl -fsSL https://tailscale.com/install.sh | sh'`.
  - `dp_ts_login` runs `run_visible "Tailscale" tailscale up`.
  - `dp_ts_dnsname` prints `.Self.DNSName` of `tailscale status --json` without the
    trailing dot. It prints nothing (and returns 1) when not logged in.
  - `dp_ts_serve_on <ts_port> <local_port>` runs
    `tailscale serve --bg --https=<ts_port> http://127.0.0.1:<local_port>`.
    - On failure it sets `DP_REASON` to the first line of the output.
    - When the output mentions HTTPS (case-insensitive), it adds "turn on HTTPS
      Certificates in the Tailscale admin console (DNS page)".
  - `dp_ts_serve_off <ts_port>` runs `tailscale serve --https=<ts_port> off`.
    Errors are ignored.
  - `dp_ts_url <ts_port>` prints `https://<dnsname>:<ts_port>`.

- [ ] **Step 1: Write the failing tests**

```bash
test_ts_dnsname_strips_dot() {
    _tailscale_reply() { [[ $1 == status ]] && echo '{"Self":{"DNSName":"srv.tail1234.ts.net."}}'; return 0; }
    assert_eq srv.tail1234.ts.net "$(dp_ts_dnsname)" "name"; assert_eq https://srv.tail1234.ts.net:8443 "$(dp_ts_url 8443)" "url"
}
test_ts_serve_args() {
    dp_ts_serve_on 8443 18000
    assert_contains "$(cat "$T/tailscale.log")" "serve --bg --https=8443 http://127.0.0.1:18000" "args"
}
test_ts_serve_https_hint() {
    _tailscale_reply() { echo "error: HTTPS is not enabled for your tailnet"; return 1; }
    assert_false fails dp_ts_serve_on 8443 18000
    assert_contains "$DP_REASON" "turn on HTTPS Certificates" "hint"
}
```

- [ ] **Step 2: Run and watch them fail**
  - Run: `tests/run.sh`
  - Expected: the 3 new tests FAIL.
- [ ] **Step 3: Implement `tailscale.sh` as the Interfaces block says.**
- [ ] **Step 4: Run the suites**
  - Run: `tests/run.sh`
  - Expected: all suites pass.
- [ ] **Step 5: Commit**
  ```bash
  git commit -m "feat(deploy): Tailscale serve" -- lib/modules/47-deploy/tailscale.sh tests/deploy_test.sh
  ```

### Task 5: Going online and offline, and URLs

**Files:**
- Create: `lib/modules/47-deploy/online.sh`.
- Test: `tests/deploy_test.sh`.

**Interfaces:**
- Consumes: Tasks 3 and 4.
- Produces:
  - `dp_online` works on the loaded app:
    - public: when `dp_cf_ready`, run `dp_cf_dns_add "$APP_HOST"` and then
      `dp_cf_apply_ingress`. When Cloudflare is not ready, return 0 (nothing to do).
    - private: run `dp_ts_serve_on "$APP_TS_PORT" "$APP_LOCAL_PORT"`.
    - none: return 0.
    - On error it returns 1 with `DP_REASON` set (from `DP_CF_ERROR` or the
      Tailscale error).
  - `dp_offline <old_mode> <old_host> <old_ts_port>` is called **after** `app.conf`
    was changed or deleted:
    - public: `dp_cf_dns_del old_host` and `dp_cf_apply_ingress` (when ready).
    - private: `dp_ts_serve_off old_ts_port`.
    - It returns 1 with `DP_REASON` when a Cloudflare call failed. It always tries
      every step.
  - `dp_url` prints the URL for the loaded app:
    - public with Cloudflare ready: `https://<APP_HOST>`
    - public with Cloudflare not ready: `no domain yet - use Quick test link`
    - private: `dp_ts_url`
    - none: `http://127.0.0.1:<APP_LOCAL_PORT> (this server only)`

- [ ] **Step 1: Write the failing tests**

```bash
test_online_public_adds_dns_and_routes() {
    _cf_ready_stub; _mkapp shop public shop.example.com 3000; dp_app_load shop
    dp_cf_dns_add() { echo "dns_add $1" >>"$T/calls"; }; dp_cf_apply_ingress() { echo ingress >>"$T/calls"; }
    dp_online; assert_eq $'dns_add shop.example.com\ningress' "$(cat "$T/calls")" "order"
}
test_online_public_without_cf_is_ok() {
    _mkapp shop public shop.example.com 3000; dp_app_load shop
    assert_true ok dp_online; assert_eq "no domain yet - use Quick test link" "$(dp_url)" "url"
}
test_offline_private_turns_serve_off() {
    dp_offline private "" 8443; assert_contains "$(cat "$T/tailscale.log")" "serve --https=8443 off" "off"
}
```
  - `_cf_ready_stub` is a harness helper that sets `CF_TOKEN=t` and
    `CF_TUNNEL_ID=t1`.
- [ ] **Step 2: Run and watch them fail**
  - Run: `tests/run.sh`
  - Expected: the 3 new tests FAIL.
- [ ] **Step 3: Implement `online.sh` as the Interfaces block says.**
- [ ] **Step 4: Run the suites**
  - Run: `tests/run.sh`
  - Expected: all suites pass.
- [ ] **Step 5: Commit**
  ```bash
  git commit -m "feat(deploy): put apps online / offline, URLs" -- lib/modules/47-deploy/online.sh tests/deploy_test.sh
  ```

### Task 6: Releases, build, start, health

**Files:**
- Create: `lib/modules/47-deploy/release.sh`.
- Test: `tests/deploy_test.sh`.

**Interfaces:**
- Consumes: `dp_compose`, `dp_services`, `dp_override_text` (Task 2).
- Produces:
  - **Source checkout:**
    - `dp_workspace` prints `$DP_RUNNER_DIR/<app>/_work/<repo-name>/<repo-name>`, where
      repo-name is the part of `APP_REPO` after the `/`.
    - `dp_git <dir> <args...>` runs `git -c safe.directory='*' -C <dir> <args...>`.
    - `dp_on_branch <ws>` checks that `git branch -r --contains HEAD` has a line equal
      to `origin/<APP_BRANCH>` (after trimming spaces).
  - **Releases:**
    - `dp_release_new <ws> <sha>` creates
      `$DP_SRV/<app>/releases/<yyyymmdd-HHMMSS>-<sha7>` (mode 755, root) and prints
      its path. It copies the checkout with
      `tar -C <ws> --exclude=.git -cf - . | tar -C <rel> -xf -`.
    - It copies `.env` from the app folder (or creates an empty one) as
      `<rel>/.env`, mode 600.
    - It writes `<appdir>/compose.server.yml` from
      `dp_override_text $(dp_services <rel>)`.
    - `dp_releases` prints release folder names, newest first.
    - `dp_current` prints the basename of the `current` link's target, or nothing.
    - `dp_set_current <rel>` runs `ln -sfn <rel> $DP_SRV/<app>/current`.
    - `dp_trim_releases <keep_also>` deletes releases beyond the newest `DP_KEEP`,
      except `dp_current` and `<keep_also>`.
    - `dp_rel_sha <release_name>` prints the sha7 part of the name.
  - **Build and start:**
    - `dp_build <rel>` runs `dp_compose <rel> build` in the background. It polls every
    `DP_POLL` seconds and, after `DP_BUILD_TIMEOUT` seconds, kills the job with TERM and
    returns 124; otherwise it returns the build's exit code. It does not use
    `timeout(1)`, which cannot run the shell functions the tests use in place of
    `docker`.
    - `dp_up <rel>` runs `dp_compose <rel> up -d --remove-orphans`.
  - `dp_health_wait <rel>` loops until `DP_WAIT` seconds have passed, sleeping
    `DP_POLL`:
    - It reads
      `docker ps -a --filter label=com.docker.compose.project=sm-<app> --format '{{.Label "com.docker.compose.service"}}|{{.State}}|{{.Status}}'`.
    - It fails at once with `DP_REASON` and `DP_BAD_SERVICE` set when it sees:
      - `exited` with a code other than 0: "service <s> exited (code N)"
      - `(unhealthy)`: "service <s> is unhealthy"
    - It counts the containers as ready when each one is either
      - running with no `(health: starting)` and no `(unhealthy)`, or
      - exited with code 0.
    - Once they are ready it calls `dp_http_ok`. When the deadline passes it fails:
      - while the containers are not ready: "not ready after <DP_WAIT> s"
      - while the containers are ready but the port gives no answer:
        "no answer on port <APP_LOCAL_PORT><APP_HEALTH_PATH>"
  - `dp_http_ok` runs
    `curl -s -o /dev/null -m 5 -w '%{http_code}' http://127.0.0.1:<APP_LOCAL_PORT><APP_HEALTH_PATH>`
    and succeeds for codes 200–499.
  - `dp_service_logs <rel> <service>` prints the last 5 lines of
    `dp_compose <rel> logs --no-color --tail 5 <service>`.

- [ ] **Step 1: Write the failing tests** (`DP_WAIT=2 DP_POLL=0` in the tests)

```bash
test_workspace_path() { _app private; assert_eq "$DP_RUNNER_DIR/shop/_work/shop/shop" "$(dp_workspace)" "path"; }
test_on_branch() {
    _app private; APP_BRANCH=main
    _git_reply() { [[ $* == *"branch -r --contains HEAD"* ]] && printf '  origin/feature\n  origin/main\n'; return 0; }
    assert_true on dp_on_branch /ws
    _git_reply() { [[ $* == *"branch -r --contains HEAD"* ]] && printf '  origin/feature\n'; return 0; }
    assert_false off dp_on_branch /ws
}
test_release_copies_without_git_and_env_600() {
    _app private; local ws=$T/ws; mkdir -p "$ws/.git" "$ws/src"; echo hi >"$ws/src/a"; mkdir -p "$DP_APPS_DIR/shop"; echo K=v >"$DP_APPS_DIR/shop/.env"
    local rel; rel=$(dp_release_new "$ws" abcdef1234)
    assert_true copied test -f "$rel/src/a"; assert_false nogit test -e "$rel/.git"
    assert_eq 600 "$(stat -c %a "$rel/.env")" "env mode"; assert_contains "$rel" "-abcdef1" "sha7 in name"
    assert_true override test -s "$DP_APPS_DIR/shop/compose.server.yml"
}
test_trim_keeps_current_and_previous() {
    _app private; local d=$DP_SRV/shop/releases i; for i in 1 2 3 4 5 6 7 8; do mkdir -p "$d/2026010$i-000000-aaaaaa$i"; done
    dp_set_current "$d/20260101-000000-aaaaaa1"; dp_trim_releases 20260102-000000-aaaaaa2
    assert_eq 7 "$(ls "$d" | wc -l)" "5 newest + current + previous"
    assert_true cur test -d "$d/20260101-000000-aaaaaa1"; assert_false old test -d "$d/20260103-000000-aaaaaa3"
}
test_health_ok_with_oneshot_exit0() {
    _app private
    _docker_reply() { [[ $1 == ps ]] && printf 'web|running|Up 3 seconds (healthy)\nmigrate|exited|Exited (0) 2 seconds ago\n'; return 0; }
    _curl_reply() { printf 404; }
    assert_true ok dp_health_wait /rel
}
test_health_fails_on_exit_code() {
    _app private
    _docker_reply() { [[ $1 == ps ]] && printf 'web|exited|Exited (1) 1 second ago\n'; return 0; }
    assert_false fails dp_health_wait /rel; assert_eq "service web exited (code 1)" "$DP_REASON" "reason"; assert_eq web "$DP_BAD_SERVICE" "svc"
}
test_health_fails_on_500() {
    _app private
    _docker_reply() { [[ $1 == ps ]] && printf 'web|running|Up 3 seconds\n'; return 0; }
    _curl_reply() { printf 502; }
    assert_false fails dp_health_wait /rel; assert_contains "$DP_REASON" "no answer on port 18000/" "reason"
}
```
  - Note: `_app` from Task 2 must also set `APP_HEALTH_PATH=/`; add that to the helper.
- [ ] **Step 2: Run and watch them fail**
  - Run: `tests/run.sh`
  - Expected: the 7 new tests FAIL.
- [ ] **Step 3: Implement `release.sh` as the Interfaces block says.**
- [ ] **Step 4: Run the suites**
  - Run: `tests/run.sh`
  - Expected: all suites pass.
- [ ] **Step 5: Commit**
  ```bash
  git commit -m "feat(deploy): releases, build, start, health check" -- lib/modules/47-deploy/release.sh tests/deploy_test.sh
  ```

### Task 7: Deploy, rollback, lock, Telegram, and the `--deploy` flag

**Files:**
- Create: `lib/modules/47-deploy/deploy.sh`.
- Modify: `server-manager.sh`:
  - the header comment gets
    `./server-manager.sh --deploy <app>   deploy an app (used by its GitHub runner)`
  - `--deploy` is added to the plain-UI line
  - after `--db-backup`, add the block
    `if [[ ${1:-} == --deploy ]]; then dp_deploy_cli "${2:-}"; exit $?; fi`
- Test: `tests/deploy_test.sh`.

**Interfaces:**
- Consumes: Tasks 1, 2, 5 and 6; `db_notify`.
- Produces:
  - `dp_deploy <app>`:
    - It checks the name (`dp_valid_app` and then `dp_app_load`; on failure
      "Unknown app: <app>", return 1).
    - It runs under `flock -w 900` on `$STATE_DIR/deploy-<app>.lock`. On timeout:
      "another deploy of <app> is still running", return 1.
    - All output goes through `dp_mask <app>`, then `tee $STATE_DIR/deploy-<app>.log`,
      to stdout.
    - Steps, in order. Each prints a `==> ` progress line.
      1. `dp_compose_version_ok`.
      2. Workspace: a missing folder or `dp_git rev-parse HEAD` failing means "no
         checkout yet - push to <branch> or run the workflow".
      3. `dp_on_branch` failing means "this commit is not on <branch> - not deployed".
      4. `dp_release_new`, `dp_ensure_networks`, then `dp_check_compose` (its
         warnings are printed).
      5. `dp_build`. On failure, with a current release:
         `Deploy FAILED: <app> <sha7> - build failed - still running <prev7>`.
         Without one: the first-deploy wording with reason "build failed".
      6. `dp_up`, then `dp_health_wait`.
      7. OK:
         - `dp_set_current`, then `dp_trim_releases <prev>`.
         - `dp_online`. When it fails, the deploy still counts as OK, but the
           message is fail-type
           `Deploy OK: … - but going online FAILED: <DP_REASON>` and the exit code
           is 1.
         - History line, then `Deploy OK: <app> <sha7> (<branch>) - <url>`.
      8. Failed with a previous release:
         - Collect `dp_service_logs` of `DP_BAD_SERVICE` (if set).
         - `dp_build` and `dp_up` the previous release folder (rewrite the override
           first), then `dp_health_wait`.
         - Send `Deploy FAILED: <app> <sha7> - <reason> - rolled back to <prev7>`,
           or the "also FAILED" wording, with the masked log lines appended after a
           newline.
      9. Failed with no previous release: `dp_compose <rel> down`, then the
         first-deploy wording.
      - Every failure path in steps 1–4 sends `Deploy FAILED: <app> <sha7|-> - <reason>`.
    - History line (tab-separated): `$(date '+%F %T')\t<app>\t<sha7>\t<OK|FAILED|ROLLED-BACK|BUILD-FAILED>\t<url|reason>`.
    - It returns 0 only for a full OK.
  - `dp_rollback <app> <release_name>` (menu):
    - It takes the same lock, then runs `dp_build`, `dp_up` and `dp_health_wait` on
      that release.
    - OK: `dp_set_current`, history `ROLLBACK`, `Rollback OK: <app> to <sha7>`.
    - Failure: `Rollback FAILED: <app> to <sha7> - <reason>`, then it tries to bring
      the previous current release back up.
  - `dp_deploy_cli <app>` runs `dp_deploy "$1"` and returns its code. `--deploy`
    passes `$2` unchanged; `dp_deploy` checks it.

- [ ] **Step 1: Write the failing tests.**
  - Helper `_deployable <app>`:
    - writes an `app.conf` (private, port 3000, local port 18000)
    - creates a workspace with one file
    - makes `_git_reply` answer `rev-parse HEAD` → `abcdef1234567` and
      `branch -r --contains` → `  origin/main`
    - makes `_docker_reply` answer `version --short` → `2.29.1`,
      `config --services` → `web`, and `config --format json` →
      `{"services":{"web":{}}}`
    - sets `HEALTH=ok|fail`, which drives a redefined `dp_health_wait`
      (`[[ $HEALTH == ok ]] || { DP_REASON="service web exited (code 1)"; DP_BAD_SERVICE=web; return 1; }`)

```bash
test_deploy_ok_first_time() {
    _deployable shop; HEALTH=ok
    assert_true ok dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "Deploy OK: shop abcdef1 (main) - https://" "telegram"
    assert_true cur test -L "$DP_SRV/shop/current"
    assert_contains "$(cat "$DP_HISTORY")" $'shop\tabcdef1\tOK' "history"
}
test_deploy_fail_rolls_back() {
    _deployable shop; mkdir -p "$DP_SRV/shop/releases/20260101-000000-1111111"; dp_set_current "$DP_SRV/shop/releases/20260101-000000-1111111"
    HEALTH=fail; dp_health_wait() { if [[ $1 == *1111111 ]]; then return 0; fi; DP_REASON="service web exited (code 1)"; DP_BAD_SERVICE=web; return 1; }
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "Deploy FAILED: shop abcdef1 - service web exited (code 1) - rolled back to 1111111" "telegram"
    assert_contains "$(readlink "$DP_SRV/shop/current")" 1111111 "current unchanged"
}
test_deploy_rollback_also_fails() {
    _deployable shop; mkdir -p "$DP_SRV/shop/releases/20260101-000000-1111111"; dp_set_current "$DP_SRV/shop/releases/20260101-000000-1111111"
    HEALTH=fail
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "rollback to 1111111 also FAILED" "telegram"
}
test_deploy_first_fail_downs() {
    _deployable shop; HEALTH=fail
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "(first deploy, nothing to roll back to)" "telegram"
    assert_contains "$(cat "$T/docker.log")" " down" "compose down"
}
test_deploy_build_fail_keeps_old() {
    _deployable shop; mkdir -p "$DP_SRV/shop/releases/20260101-000000-1111111"; dp_set_current "$DP_SRV/shop/releases/20260101-000000-1111111"
    dp_build() { return 1; }
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "build failed - still running 1111111" "telegram"
    assert_not_contains "$(cat "$T/docker.log")" " up -d" "nothing started"
}
test_deploy_refuses_other_branch() {
    _deployable shop; _git_reply() { case $* in *rev-parse*) echo abcdef1234567;; *branch*) echo '  origin/feature';; esac; }
    assert_false fails dp_deploy shop
    assert_contains "$(cat "$T/tg.log")" "this commit is not on main - not deployed" "reason"
}
test_deploy_no_checkout() {
    _deployable shop; rm -rf "$(APP_REPO=me/shop APP_NAME=shop dp_workspace)"
    assert_false fails dp_deploy shop; assert_contains "$(cat "$T/tg.log")" "no checkout yet" "reason"
}
test_deploy_rejects_bad_name() {
    local n; for n in ../x "a b" Shop ""; do assert_false "name $n" dp_deploy "$n"; done
    assert_eq 0 "$(wc -l <"$T/docker.log")" "no docker call"
}
test_deploy_masks_secrets() {
    _deployable shop; echo 'API_KEY=supersecret99' >"$DP_APPS_DIR/shop/.env"; HEALTH=fail
    dp_service_logs() { echo "boom key=supersecret99"; }
    local out; out=$(dp_deploy shop 2>&1)
    assert_not_contains "$out$(cat "$T/tg.log" "$STATE_DIR/deploy-shop.log")" supersecret99 "masked everywhere"
    assert_contains "$(cat "$T/tg.log")" "key=***" "masked line kept"
}
test_deploy_lock_waits() {
    _deployable shop; HEALTH=ok
    ( flock 9; sleep 2 ) 9>"$STATE_DIR/deploy-shop.lock" &
    sleep 0.3; local t0=$SECONDS; dp_deploy shop >/dev/null; assert_true waited test $(( SECONDS - t0 )) -ge 1
    wait
}
test_cli_flag_wired() { assert_contains "$(cat /src/server-manager.sh)" 'dp_deploy_cli "${2:-}"' "flag"; }
```

- [ ] **Step 2: Run and watch them fail**
  - Run: `tests/run.sh`
  - Expected: the 11 new tests FAIL.
- [ ] **Step 3: Implement `deploy.sh` and the `server-manager.sh` changes as the
  Interfaces block says.**
- [ ] **Step 4: Run the suites**
  - Run: `tests/run.sh`
  - Expected: all suites pass.
- [ ] **Step 5: Commit**
  ```bash
  git commit -m "feat(deploy): deploy with health check, rollback, lock, Telegram, --deploy flag" -- lib/modules/47-deploy/deploy.sh server-manager.sh tests/deploy_test.sh
  ```

### Task 8: GitHub runner, sudo rule, workflow text

**Files:**
- Create: `lib/modules/47-deploy/runner.sh`.
- Test: `tests/deploy_test.sh`.

**Interfaces:**
- Produces:
  - **Runner user:** `dp_runner_user_ensure` runs
    `useradd --system --create-home --home-dir /var/lib/gh-runner --shell /usr/sbin/nologin gh-runner`
    when that user is missing (`getent passwd`).
  - **Sudo rule:**
    - `dp_sudoers_text` prints exactly
      `gh-runner ALL=(root) NOPASSWD: <BASE_DIR>/server-manager.sh --deploy *`.
      `BASE_DIR` comes from `readlink -f` of the running `server-manager.sh`
      (exported by the entry point as `SM_BASE_DIR`). The fallback is the folder
      two levels above `lib/modules/47-deploy`.
    - `dp_sudoers_install` writes a temporary file (mode 440) and runs
      `visudo -cf` on it. Only when that passes does it move the file to
      `$DP_SUDOERS`. It returns 1 and leaves the file untouched when the check
      fails.
  - **Runner download:**
    - `dp_runner_arch` maps `uname -m`: `x86_64` → `x64`, `aarch64` → `arm64`. Any
      other value returns 1.
    - `dp_runner_latest` prints the version without the `v`, from
      `curl -fsSL https://api.github.com/repos/actions/runner/releases/latest | jq -r .tag_name`.
  - **Install:** `dp_runner_install <app> <reg_token>` runs:
    1. `dp_runner_user_ensure` and `dp_sudoers_install`
    2. download
       `https://github.com/actions/runner/releases/download/v<V>/actions-runner-linux-<arch>-<V>.tar.gz`
       into `$DP_RUNNER_DIR/<app>`, extract it, and `chown -R gh-runner`
    3. as `gh-runner`, through `runuser -u gh-runner -- ./config.sh --unattended --url https://github.com/<APP_REPO> --token <tok> --name <hostname>-<app> --labels sm-<app> --replace`
    4. `./svc.sh install gh-runner`, then `./svc.sh start`
    - On failure it returns 1 with `DP_REASON`.
  - **State:** `dp_runner_state <app>` prints `running`, `stopped` or `not installed`.
    It reads the unit name from `$DP_RUNNER_DIR/<app>/.service`, then runs
    `systemctl is-active`.
  - **Remove:** `dp_runner_remove <app> [removal_token]` runs `svc.sh stop`, then
    `svc.sh uninstall`. With a token it runs `config.sh remove --token <tok>`.
    Then it deletes the folder.
  - **Workflow text:** `dp_workflow_text <app>` prints the workflow YAML from the
    spec, with branch, label `sm-<app>`, `concurrency: deploy-<app>`, and
    `run: sudo <BASE_DIR>/server-manager.sh --deploy <app>`.

- [ ] **Step 1: Write the failing tests**

```bash
test_sudoers_text_is_narrow() {
    SM_BASE_DIR=/opt/server-manager
    assert_eq "gh-runner ALL=(root) NOPASSWD: /opt/server-manager/server-manager.sh --deploy *" "$(dp_sudoers_text)" "rule"
}
test_sudoers_not_installed_when_visudo_fails() {
    _visudo_reply() { return 1; }
    assert_false fails dp_sudoers_install; assert_false absent test -e "$DP_SUDOERS"
}
test_runner_arch() { uname() { echo aarch64; }; assert_eq arm64 "$(dp_runner_arch)" "arm"; uname() { echo x86_64; }; assert_eq x64 "$(dp_runner_arch)" "x64"; }
test_workflow_text() {
    SM_BASE_DIR=/opt/server-manager; _mkapp shop private "" 3000; dp_app_load shop
    local w; w=$(dp_workflow_text shop)
    assert_contains "$w" "runs-on: [self-hosted, sm-shop]" "label"; assert_contains "$w" "branches: [main]" "branch"
    assert_contains "$w" "uses: actions/checkout@v4" "checkout"; assert_contains "$w" "run: sudo /opt/server-manager/server-manager.sh --deploy shop" "run"
    assert_contains "$w" "concurrency: deploy-shop" "concurrency"
}
test_runner_state_not_installed() { assert_eq "not installed" "$(dp_runner_state shop)" "state"; }
```
- [ ] **Step 2: Run and watch them fail**
  - Run: `tests/run.sh`
  - Expected: the 5 new tests FAIL.
- [ ] **Step 3: Implement `runner.sh`.** Also add `export SM_BASE_DIR="$BASE_DIR"` to
  `server-manager.sh`, right after `BASE_DIR` is set.
- [ ] **Step 4: Run the suites**
  - Run: `tests/run.sh`
  - Expected: all suites pass.
- [ ] **Step 5: Commit**
  ```bash
  git commit -m "feat(deploy): GitHub runner install/remove, narrow sudo rule, workflow text" -- lib/modules/47-deploy/runner.sh server-manager.sh tests/deploy_test.sh
  ```

### Task 9: App flows (add, edit, .env, remove)

**Files:**
- Create: `lib/modules/47-deploy/apps.sh`.
- Test: `tests/deploy_test.sh`.

**Interfaces:**
- Consumes: every task above; `db_need_running`, `db_create_user`, `db_drop_db`,
  `db_drop_user`.
- Produces (interactive, driven by `ANSWERS` in tests):
  - `dp_add_app` asks, in order:
    1. name, repo, branch [main], compose [docker-compose.prod.yml], service,
       container port
    2. mode menu: `public|private|none`
       - public: asks the hostname (when `dp_cf_ready`, checks `dp_cf_zone_for`
         and that no other app uses the name). When Cloudflare is not ready, it
         shows a note about the Quick test link.
       - private: needs `dp_ts_installed`, otherwise a message and back. The tool
         picks `APP_TS_PORT=$(dp_free_port 8443)`.
    3. `APP_LOCAL_PORT=$(dp_free_port 18000)`
    4. DB yes/no. On yes: `db_need_running`, then `p=$(db_create_user <dbname> <dbname>)`,
       then add `DATABASE_URL=postgresql://<dbname>:<p>@server-manager-postgres:5432/<dbname>`
       to `.env` (600), and set `APP_DB=<dbname>`.
    5. `dp_app_save`
    6. Runner token input (an empty answer skips it, with a message saying the
       runner can be installed later from Edit), then `dp_runner_install`.
    7. `ui_text` shows `dp_workflow_text` with the path to save it under,
       `.github/workflows/deploy.yml`.
    8. `db_notify ok "App added: <app>"`.
    - Any invalid answer shows a message and asks that field again. An empty answer
      or Cancel stops without saving.
  - `dp_edit_app <app>` is a menu:
    - Branch, Service and port, Mode and hostname, Health path, Edit .env, Runner
      (install/reinstall/remove), Show workflow.
    - A mode or hostname change saves the conf, then calls
      `dp_offline <old_mode> <old_host> <old_ts_port>`, then `dp_online`.
    - Each change ends with `ui_yesno "Deploy now?"` and then `dp_deploy`.
  - `dp_edit_env <app>` runs `run_visible "Edit .env" "${EDITOR_CMD:-nano}" <file>`,
    falling back to `vi` when nano is missing. Mode 600 is kept.
  - `dp_remove_app <app>`:
    1. yes/no.
    2. `dp_compose "$DP_SRV/<app>/current" down`, adding `-v` only when a second
       yes/no is answered yes.
    3. `dp_quick_stop`, `dp_runner_remove`, then remove the conf folder and
       `$DP_SRV/<app>`.
    4. `dp_offline <mode> <host> <ts_port>`. When it fails:
       `ui_msg "Some parts are left in Cloudflare: DNS record <host> and its route. Remove them in the Cloudflare dashboard."`.
    5. When `APP_DB` is set, a yes/no (default no) to drop the database and user,
       with the text "back it up first: Database > Backup now".
    6. `db_notify ok "App removed: <app>"`.

- [ ] **Step 1: Write the failing tests**

```bash
test_add_app_private_writes_conf() {
    dp_ts_installed() { return 0; }; dp_runner_install() { echo "runner $*" >>"$T/calls"; }
    ANSWERS=$'shop\nme/shop\n\n\nweb\n3000\nprivate\nno\nREGTOKEN'
    dp_add_app; dp_app_load shop
    assert_eq private "$APP_MODE" "mode"; assert_eq 18000 "$APP_LOCAL_PORT" "local"; assert_eq 8443 "$APP_TS_PORT" "ts"
    assert_eq main "$APP_BRANCH" "default branch"; assert_contains "$(cat "$T/calls")" "runner shop REGTOKEN" "runner"
    assert_contains "$(cat "$T/ui.log")" "--deploy shop" "workflow shown"; assert_contains "$(cat "$T/tg.log")" "App added: shop" "tg"
}
test_add_app_refuses_bad_then_takes_good_name() {
    dp_ts_installed() { return 0; }; dp_runner_install() { :; }
    ANSWERS=$'Bad Name\nshop\nme/shop\n\n\nweb\n3000\nnone\nno\n'
    dp_add_app; assert_true saved test -f "$DP_APPS_DIR/shop/app.conf"
}
test_add_app_with_db_writes_url() {
    dp_ts_installed() { return 0; }; dp_runner_install() { :; }; db_need_running() { return 0; }; db_create_user() { printf 'PW12345678'; }
    ANSWERS=$'shop-web\nme/shop\n\n\nweb\n3000\nnone\nyes\n'
    dp_add_app
    assert_contains "$(cat "$DP_APPS_DIR/shop-web/.env")" "DATABASE_URL=postgresql://shop_web:PW12345678@server-manager-postgres:5432/shop_web" "url"
    assert_eq 600 "$(stat -c %a "$DP_APPS_DIR/shop-web/.env")" "mode"
}
test_add_app_public_refuses_used_host() {
    _cf_ready_stub; dp_cf_zone_for() { echo z1; }; dp_runner_install() { :; }; _mkapp other public shop.example.com 80
    ANSWERS=$'shop\nme/shop\n\n\nweb\n3000\npublic\nshop.example.com\n'
    dp_add_app; assert_false notsaved test -f "$DP_APPS_DIR/shop/app.conf"; assert_contains "$(cat "$T/ui.log")" "already used by other" "msg"
}
test_edit_mode_moves_online() {
    _mkapp shop private "" 3000; echo APP_TS_PORT=8443 >>"$DP_APPS_DIR/shop/app.conf"; _cf_ready_stub; dp_cf_zone_for() { echo z1; }
    dp_offline() { echo "offline $*" >>"$T/calls"; }; dp_online() { echo "online $APP_MODE" >>"$T/calls"; }; dp_deploy() { :; }
    ANSWERS=$'Mode and hostname\npublic\nshop.example.com\nno'
    dp_edit_app shop
    assert_eq $'offline private  8443\nonline public' "$(cat "$T/calls")" "offline old, online new"
}
test_remove_app_survives_cf_error() {
    _mkapp shop public shop.example.com 3000; _cf_ready_stub; dp_runner_remove() { :; }; dp_quick_stop() { :; }
    dp_offline() { DP_REASON="Invalid API Token"; return 1; }
    ANSWERS=$'yes\nno'
    dp_remove_app shop
    assert_false gone test -e "$DP_APPS_DIR/shop"; assert_contains "$(cat "$T/ui.log")" "left in Cloudflare" "warned"
    assert_contains "$(cat "$T/tg.log")" "App removed: shop" "tg"
}
```
  - Note: when `ui_menu` returns a tag, the `ANSWERS` lines for menus are the tag
    text. Pick tags equal to the item names shown.
- [ ] **Step 2: Run and watch them fail**
  - Run: `tests/run.sh`
  - Expected: the 6 new tests FAIL.
- [ ] **Step 3: Implement `apps.sh` as the Interfaces block says.**
- [ ] **Step 4: Run the suites**
  - Run: `tests/run.sh`
  - Expected: all suites pass.
- [ ] **Step 5: Commit**
  ```bash
  git commit -m "feat(deploy): add, edit, remove apps; .env; database link" -- lib/modules/47-deploy/apps.sh tests/deploy_test.sh
  ```

### Task 10: Menus, logs, help

**Files:**
- Create: `lib/modules/47-deploy/menu.sh`, `lib/modules/47-deploy/help.sh`.
- Modify: `lib/modules/47-deploy/module.sh`, to remove the placeholder `dp_menu`
  and update the header comment that lists the files.
- Modify: `tests/ui_test.sh`, to add `test_notags_deploy`.
- Test: `tests/deploy_test.sh`.

**Interfaces:**
- Produces:
  - **Main menu:** `dp_menu`. The header text is
    `<N> app(s) · Cloudflare: <zones|not set up> · Tailscale: <dnsname|not set up>`.
    Items, with `UI_NOTAGS=1`:
    - `Apps - add, edit, remove web apps`
    - `Deploy now - deploy an app again from this server`
    - `Rollback - go back to an earlier version of an app`
    - `Logs - deploy history, last deploy output, app logs`
    - `Cloudflare - API token, tunnel, quick test link`
    - `Tailscale - install, log in, status`
    - `Help - how deploys work, what to put in the repo`
  - `dp_pick_app <title>` is a tagged picker. Each item text is
    `<mode> · <runner state> · last: <OK|FAILED|-> <date>`.
  - **Apps menu:** `dp_apps_menu` offers `Add app - …` plus the apps (picking one
    opens `dp_edit_app`) and `Remove app - …`.
  - **Deploy now:** `dp_deploy_now_menu` picks an app, then runs `dp_deploy` under
    `run_visible` so the output streams.
  - **Rollback:** `dp_rollback_menu` picks an app, then a release (newest first,
    item text `<time> <sha7> <OK|FAILED>` from history), asks yes/no, then runs
    `dp_rollback` under `run_visible`.
  - **Logs:** `dp_logs_menu` offers:
    - `Deploy history - newest first, all apps` (`tac $DP_HISTORY | column -t -s $'\t'`)
    - `Last deploy output - one app`
    - `App logs - last 200 lines of an app`
    - Each one shows its text masked in `ui_text`.
  - **Cloudflare:** `dp_cf_menu` offers:
    - `Connect - paste a Cloudflare API token` (`ui_password`)
    - `Status - domains, tunnel, routes`
    - `Quick test link - a temporary trycloudflare.com address`
      (on success it shows the URL and sends `db_notify ok "Quick test link for <app>: <url>"`)
    - `Stop test link - …`
    - `Disconnect - remove the tunnel and this tool's DNS records`
  - **Tailscale:** `dp_ts_menu` offers `Install`, `Log in`, `Status`, each with
    " - " text.
  - **Help:** `dp_help`, in `help.sh`, covers:
    - the flow
    - the token steps for Cloudflare and GitHub
    - the workflow file
    - named volumes, not `./data`
    - turning on Tailscale HTTPS certificates
    - the trust note from the spec (2FA, trusted actions only, lock files)
  - `test_notags_deploy` calls
    `assert_notags /src/lib/modules/47-deploy/menu.sh "Deploy" "Apps" "Deploy now" "Rollback" "Logs" "Cloudflare" "Tailscale"`.

- [ ] **Step 1: Write the failing tests**

```bash
test_menu_header_counts() {
    _mkapp a none "" 1; _mkapp b none "" 2; dp_ts_dnsname() { echo srv.ts.net; }
    assert_contains "$(dp_menu_header)" "2 app(s) · Cloudflare: not set up · Tailscale: srv.ts.net" "header"
}
test_help_mentions_trust_and_volumes() {
    local h; h=$(dp_help_text)
    assert_contains "$h" "2FA" "trust"; assert_contains "$h" "named volume" "volumes"; assert_contains "$h" "HTTPS Certificates" "tailscale"
}
```
  - Add `test_notags_deploy` to `tests/ui_test.sh`.
  - Note: split `dp_menu_header` and `dp_help_text` out, so they can be tested.
- [ ] **Step 2: Run and watch them fail**
  - Run: `tests/run.sh`
  - Expected: the 3 new tests FAIL.
- [ ] **Step 3: Implement `menu.sh` and `help.sh`, and remove the placeholder.**
- [ ] **Step 4: Run the suites**
  - Run: `tests/run.sh`
  - Expected: all suites pass, including the ui static tests for item length and
    breadcrumbs.
- [ ] **Step 5: Check it on a real screen**
  - Run: `docker run --rm -it -v "$PWD:/src:ro" server-manager-test bash /src/server-manager.sh`
    in an 80x24 tmux.
  - Expected: Deploy and Help render with no cut text.
- [ ] **Step 6: Commit**
  ```bash
  git commit -m "feat(deploy): menus, logs, help" -- lib/modules/47-deploy tests/ui_test.sh tests/deploy_test.sh
  ```

### Task 11: End-to-end with real Docker

**Files:**
- Create: `tests/e2e_deploy.sh`. It is not part of `run.sh`, and its header gives
  the run command, in the style of `e2e_database.sh`.

**What it does:**
- **Setup:**
  - Install `docker-cli docker-compose iproute2 jq git`.
  - Source the libraries with every path under `$E2E` (mounted at the same path).
  - Use stub UIs and `tg_load` returning 1.
  - Set `DP_WAIT=60`.
- **Fake checkout:**
  - Create a git repo at `$DP_RUNNER_DIR/demo/_work/demo/demo`, with a branch and
    `refs/remotes/origin/main` set to HEAD.
  - Its `docker-compose.prod.yml` holds service `web`: `image: nginx:alpine`, a
    healthcheck with `wget -qO- http://127.0.0.1/`, and port 80.
  - Its `index.html` says `v1`.
  - The app is `demo`, private mode is not used: `APP_MODE=none`,
    `APP_LOCAL_PORT=18080`.
- **Checks:**
  1. `dp_deploy demo` returns 0, and `curl 127.0.0.1:18080` from inside the
     container's network namespace says `v1`. The test container runs with
     `--network host` so the published port is reachable.
  2. Commit v2, which breaks the healthcheck by changing it to `exit 1`.
     `dp_deploy demo` returns 1, the history has `ROLLED-BACK`, `current` points
     at v1, and curl says `v1`.
  3. Commit v3, which is good. The deploy returns 0 and curl says `v3`.
  4. `dp_rollback demo <v1 release>` returns 0 and curl says `v1`.
- **Cleanup:** `docker compose -p sm-demo down -v`, `docker network rm
  server-manager-web`, and an alpine `rm` of the `$E2E` folders (including the
  log).

- [ ] **Step 1: Write the script.**
- [ ] **Step 2: Run it**
  ```bash
  E2E=$PWD/.superpowers/e2e-deploy; mkdir -p "$E2E"
  docker run --rm --network host -v /var/run/docker.sock:/var/run/docker.sock -v "$PWD:/src:ro" -v "$E2E:$E2E" -e E2E="$E2E" server-manager-test bash /src/tests/e2e_deploy.sh
  ```
  - Expected: `---- 0 failure(s)`, and no `sm-demo` container is left.
- [ ] **Step 3: Commit**
  ```bash
  git commit -m "test(deploy): end-to-end deploy, rollback with real Docker" -- tests/e2e_deploy.sh
  ```
