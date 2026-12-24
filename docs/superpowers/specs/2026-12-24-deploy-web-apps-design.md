# Deploy menu: web apps from GitHub, public via Cloudflare Tunnel, private via Tailscale

## Intent
The owner writes web apps in private GitHub repos. Each repo has a
`docker-compose.prod.yml`. When they push to the app's branch, the server should
take the new code, run it, and put it online. The app goes on the internet through
Cloudflare Tunnel (public apps) or only inside the owner's tailnet through Tailscale
(private apps). The owner should not have to SSH in. They should hear on Telegram
whether it worked. A bad version must not leave the site down.

## Decisions (user)
- New main-menu entry **Deploy**.
- Code comes through a **self-hosted GitHub Actions runner** on this server.
  All repos are **private**.
- **server-manager does the deploy; the runner only starts it.** The repo's
  workflow is `actions/checkout` plus one line:
  `sudo <tool>/server-manager.sh --deploy <app>`. Fetching the code, compose up,
  the health check, putting the app online, rollback and Telegram all live in
  server-manager. "Deploy now" in the menu runs the same code.
- The app runs from the repo's **`docker-compose.prod.yml`**.
- **Public app → Cloudflare Tunnel.** server-manager creates the hostname by
  itself through the **Cloudflare API** with a token the owner pastes once. That
  covers the tunnel, its routes and the DNS record. The owner has **no domain
  yet**, so a **quick test tunnel** (`*.trycloudflare.com`, the URL changes on
  restart) is offered until they have one.
- **Private app → Tailscale**, using **one name for the machine and one HTTPS port
  per app**, for example `https://server.tailnet.ts.net:8443`, with
  `tailscale serve`.
- **No nginx.** cloudflared or Tailscale talk straight to the app. Do not use
  the owner's `docker-nginx-cloudflared` template.
- **App secrets live on the server**, in a `.env` per app that is edited in the
  menu. They never go through GitHub. When adding an app, the owner can let the
  tool create a database and user in the central PostgreSQL (the Database menu)
  and write `DATABASE_URL` into the `.env`.
- **A failed deploy rolls back automatically** to the previous version. Telegram
  gets "FAILED ... rolled back to ...", and the GitHub Actions job ends red.
- Telegram messages for deploy OK and for deploy FAILED, sent the same way as
  Alerts and Database messages (`alert_event` via `db_notify`-style helper).
- Builder's calls, stated to the user and not objected to:
  - The repo stays unchanged. The tool writes its own compose override file, which
    joins the app to the needed networks and publishes its port.
  - The tool copies the runner's checkout into a versioned release folder and
    runs from there. The server needs no GitHub deploy key.
  - The tool keeps 5 releases.
  - Only one deploy runs at a time per app; a second one waits.
- **Trust (user):** the owner is the only person who pushes to these repos and runs the server.
  Anyone who can push can get root through the compose file, and that is accepted. There is no
  policy check on the compose file. Help says so, and gives three tips: turn on 2FA/passkey for
  GitHub, use only trusted actions (the workflow uses only `actions/checkout`), and commit lock
  files for app packages.
  - The health check rule: services running/healthy, then the app's port
    answers, all within 2 minutes.

## Goals / non-goals / anti-goals
- Goal: from a repo with a working `docker-compose.prod.yml` to "push to main →
  site updated → Telegram says so". Every step is done in the menu, except
  copying one token from GitHub, one from Cloudflare, and the workflow file into
  the repo.
- Non-goals (this round):
  - Building images elsewhere or pushing them to a registry.
  - Many servers or load balancing.
  - Public repos.
  - nginx or any other web server in front.
  - GitHub Secrets.
  - Zero-downtime (blue/green) switching. A short gap during `up` is fine.
  - Database migrations or rolling them back.
- Anti-goals:
  - A secret from `.env` showing in the GitHub Actions log, Telegram, or the
    tool's log.
  - A broken new version left running with no message.
  - A deploy reporting OK while the site does not answer.
  - The runner user getting a general sudo rule: it may only run `--deploy <app>`.
    (Accepted, written down after the final review: whatever runs in a workflow or as
    the runner user can still reach root through the compose file it deploys, the
    same trust as "anyone who can push". The tool also refuses symlinked checkout
    paths and never lets the checkout set the release folder's mode or its .env.)
  - Removing an app leaving its DNS record or tunnel route pointing at nothing,
    or deleting DNS records the tool did not make.
  - App data lost on a normal redeploy.

## Approaches
One sensible way was found; the user's choices fixed most of it.
- **Chosen: server-manager is the deploy engine and the runner is the trigger.**
  All logic is in one tested place, and redeploy and rollback work from the menu.
  The cost is one narrow sudo rule.
- The workflow doing everything itself was rejected by the user: the logic is
  spread across every repo, and the menu cannot redeploy.
- Cloudflare hostnames set by hand in the dashboard were rejected by the user:
  every add or remove would mean a trip to the dashboard, and the routes could
  drift from what the tool thinks.
- A Tailscale sidecar per app (one name per app) was rejected by the user: it
  needs an OAuth client, and every app becomes another tailnet device.
- cloudflared per app, rather than one per server, was rejected: with one tunnel
  per server, the token and the container are managed once.

## Design

### Module
- Folder `lib/modules/47-deploy/`, which places it after Database and before Log
  Viewer.
- `register_module "Deploy" "web apps from GitHub, online via Cloudflare or Tailscale"`.
- Fixed menus follow `UI_NOTAGS=1` and the "<Item> - <what it does>" style. App
  pickers keep their tags.

```
Deploy
  Apps        - add, edit, remove web apps
  Deploy now  - deploy an app again from this server
  Rollback    - go back to an earlier version of an app
  Logs        - deploy history, last deploy output, app logs
  Cloudflare  - API token, tunnel, quick test link
  Tailscale   - install, log in, status
  Help        - how deploys work, what to put in the repo
```
- The header shows the app count, the Cloudflare state (connected domain(s) or
  "not set up"), and the Tailscale state (machine name or "not set up").

### Files on the server
- `/etc/server-manager/apps/<app>/app.conf` holds `KEY=value` settings, checked on
  load like `db_load`:
  - `APP_REPO` (`owner/name`), `APP_BRANCH` (default `main`).
  - `APP_COMPOSE` (default `docker-compose.prod.yml`).
  - `APP_SERVICE` and `APP_PORT`: the compose service and its container port to
    put online.
  - `APP_MODE`: `public`, `private`, or `none` (runs, but not online).
  - `APP_HOST`: the public hostname.
  - `APP_TS_PORT`: the HTTPS port on Tailscale.
  - `APP_LOCAL_PORT`: the `127.0.0.1` port the app is published on.
  - `APP_HEALTH_PATH` (default `/`).
  - `APP_DB`: the database name, or empty.
- `/etc/server-manager/apps/<app>/.env` (600). It is copied into each release as
  `.env`, so both `${VAR}` substitution and `env_file: .env` work.
- `/etc/server-manager/apps/<app>/compose.server.yml` is written by the tool on
  every deploy (see Override).
- `/srv/apps/<app>/releases/<yyyymmdd-HHMMSS>-<sha7>/` holds the code copied
  from the checkout, without `.git`.
  - `/srv/apps/<app>/current` is a symlink to the live release.
  - The newest 5 releases are kept. The live one and the one before it are never
    trimmed.
- `/etc/server-manager/cloudflare.conf` (600) holds `CF_TOKEN`, `CF_ACCOUNT`,
  `CF_TUNNEL_ID` and `CF_TUNNEL_NAME`.
- `/etc/server-manager/cloudflared/compose.yml` and `tunnel.env` (600,
  `TUNNEL_TOKEN=`).
- `$STATE_DIR/deploy-history.log` gets one line per deploy: time, app, sha,
  OK|FAILED|ROLLED-BACK, URL.
- `$STATE_DIR/deploy-<app>.log` is the full output of the last deploy.
- Tools needed:
  - `jq`, installed with apt the first time it is needed; the Cloudflare API and
    `tailscale status --json` need it.
  - `git`, `curl`, `tar`.
  - Docker with the compose plugin (reuse `db_need_docker` and its messages).

### Names and checks
- **App name:** `^[a-z][a-z0-9-]{0,30}$`, unique. The compose project name is
  `sm-<app>`. Because it is the same for every release, named volumes and
  containers carry over from release to release.
- **Repo:** `^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$`.
- **Branch:** `^[A-Za-z0-9._/-]+$`.
- **Service:** must appear in `docker compose config --services` of the first
  checkout. Before the first checkout it is accepted as typed and checked at the
  first deploy.
- **Hostname:** must end in one of the zones the Cloudflare token can see, and
  must not be in use by another app.
- **Ports:** ports the tool picks come from free ports (`ss`, like
  `db_free_port`). `APP_LOCAL_PORT` starts at 18000. `APP_TS_PORT` starts at
  8443 and skips ports already used by `tailscale serve`.
- **Relative bind mounts:** at the first deploy, the tool warns once when the
  compose file mounts a relative folder (`./data:`). That folder sits inside the
  release folder, so it would start empty on every release. The message says to
  use a named volume or an absolute path.

### Override (`compose.server.yml`)
Written on each deploy from `app.conf`:
- **Ports (builder's call):** the repo's own `ports:` on `APP_SERVICE` are cleared with `ports: !reset []`
  before the tool's own port is added (needs compose 2.24 or newer; checked, with the upgrade hint).
  If any other service publishes a port on an address other than 127.0.0.1, or uses
  `network_mode: host`, the deploy is refused with a message naming the service: Docker ports skip
  the UFW firewall, so a "private" app could otherwise be open to the internet.
- `APP_SERVICE` gets `ports: ["127.0.0.1:<APP_LOCAL_PORT>:<APP_PORT>"]` in every
  mode. This serves the health check, `tailscale serve`, and the owner on the
  server.
- Public mode:
  - `APP_SERVICE` joins the external network `server-manager-web` with the alias
    `app-<app>`.
  - It also keeps `default`, because listing networks replaces the default
    network.
- When `APP_DB` is set, **every** service joins `server-manager-db`, plus
  `default`. Any worker in the compose file can then reach
  `server-manager-postgres`.
- The tool creates the external networks if they are missing.

### Deploy (`server-manager.sh --deploy <app>`)
`--deploy` sets the plain UI, like `--db-backup`, and prints progress lines to
stdout, which show in the GitHub Actions log. The exit code is 0 for OK and 1 for
failed (rolled back or not).

1. Check the app name and load `app.conf`.
2. Take the lock `$STATE_DIR/deploy-<app>.lock` with flock. It waits up to 15
   minutes, then fails with "another deploy is still running".
3. **Source:** the runner's checkout,
   `/opt/actions-runner/<app>/_work/<repo-name>/<repo-name>`. The path comes from
   the runner folder and `APP_REPO`; it is never an argument.
   - Read the commit with `git -c safe.directory='*' -C <ws> rev-parse HEAD`.
   - If there is no checkout yet, the deploy fails with "push to <branch> first,
     or run the workflow".
3b. **Branch check (builder's call):** the checked-out commit must be on `origin/<APP_BRANCH>`
   (`git branch -r --contains HEAD`). A manual workflow run from another branch is refused with
   "this commit is not on <branch> - not deployed". Deploy now uses the same check.
4. Copy the checkout into a new release folder with `tar --exclude=.git`, owned
   by root. Copy `.env` in as mode 600, then write the override.
5. **Build first (builder's call):** `docker compose ... build` with its own limit of 20 minutes.
   A failed build changes nothing - the old version keeps running - and Telegram gets
   `Deploy FAILED: <app> <sha7> - build failed - still running <prev sha7>`; exit 1, no rollback needed.
   Then `docker compose -p sm-<app> --project-directory <rel> -f <rel>/<APP_COMPOSE>
   -f compose.server.yml up -d --remove-orphans`. The 2-minute limit covers start + health only.
   The tool polls the containers itself (not `--wait`): each must be running (and healthy when it has
   a healthcheck); a container that exited with code 0 (a one-shot job such as migrate) is fine,
   one that exited non-zero or keeps restarting is a failure.
6. **Health check:**
   - Within the same 2 minutes,
     `curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:<APP_LOCAL_PORT><APP_HEALTH_PATH>`
     must return a code from 200 to 499.
   - It retries every 3 s until the 120 s deadline.
7. **OK:**
   - Point `current` at the new release and trim old releases.
   - Make sure the app is online: the Cloudflare ingress and DNS, or
     `tailscale serve`, are present (see below).
   - Write the history line, then send Telegram
     `Deploy OK: <app> <sha7> (<branch>) - <url>`.
8. **Failed, with a previous release:**
   - Collect the last 5 log lines of the failing service.
   - Run `up` again on the previous release, using the same project, override and
     `.env`, with `--build` (the cache makes it quick), and check health the same
     way.
   - Send Telegram
     `Deploy FAILED: <app> <sha7> - <reason> - rolled back to <prev sha7>`, plus
     those lines.
   - If the rollback fails too, the message says
     `... - rollback to <prev> also FAILED`.
   - Exit 1.
9. **Failed on the first deploy:** run `compose down` (volumes kept), send
   Telegram `Deploy FAILED: <app> <sha7> - <reason> (first deploy, nothing to
   roll back to)`, and exit 1.
10. **Masking:**
    - Before any text leaves the tool (stdout, Telegram, log), every `.env` value
      of 6 or more characters is replaced with `***`.
    - This covers the 5 log lines, the reason, and the compose output that goes
      to stdout.

**Deploy now** (menu) runs the same steps on the runner's current checkout. It
is used after editing `.env` or settings, or to retry.

**Rollback** (menu):
- Pick one of the kept releases, newest first, showing time, sha and OK/FAILED.
- The tool runs `up` on it and checks health.
- On OK it moves `current` and sends Telegram
  `Rollback OK: <app> to <sha7>`. On failure it sends a FAILED message.
- It uses the same lock as Deploy.

### Cloudflare
- **Connect** (paste the API token):
  - Check it with `GET /user/tokens/verify`, then list zones with `GET /zones`.
    `CF_ACCOUNT` is the account of the first zone.
  - Find the tunnel named `server-manager-<hostname>`, or create it with
    `POST /accounts/{acc}/cfd_tunnel` (`config_src: "cloudflare"`).
  - Get its run token from `GET .../cfd_tunnel/{id}/token`, write `tunnel.env`,
    then write and start the cloudflared compose. That compose runs container
    `server-manager-cloudflared` with image `cloudflare/cloudflared:latest`,
    command `tunnel --no-autoupdate run`, on network `server-manager-web`, with
    `restart: unless-stopped`.
  - A bad token, or a token with no zones, keeps the old config. This follows
    the Database Drive rule.
  - The help text gives the token steps:
    1. My Profile > API Tokens > Custom token.
    2. Permissions:
       - Account · Cloudflare Tunnel · Edit
       - Zone · DNS · Edit
       - Zone · Zone · Read
    3. Zone Resources: the owner's domain(s).
- **Routes:**
  - After any change to a public app (add, edit, remove, or mode change), the
    tool rebuilds the whole ingress list from all `app.conf` files with
    `APP_MODE=public`:
    `[{hostname, service: "http://app-<app>:<APP_PORT>"}..., {service: "http_status:404"}]`.
  - It sends the list with `PUT .../cfd_tunnel/{id}/configurations`. Local
    `app.conf` files are the single source of truth.
- **DNS:**
  - Create a proxied CNAME `<host>` → `<tunnel-id>.cfargotunnel.com`.
  - If a record with that name already exists and points somewhere else, stop and
    say so; never overwrite it.
  - When removing a record, delete it only if its content is this tunnel.
- **Quick test link** (no domain needed):
  - Runs `server-manager-quick-<app>` with
    `cloudflared tunnel --no-autoupdate --url http://app-<app>:<APP_PORT>` on
    `server-manager-web`.
  - Reads the `https://*.trycloudflare.com` URL from its logs, shows it and
    sends it on Telegram. It can be stopped from the same menu.
  - It is labeled "for testing - the address changes every time".
  - It works for apps in `public` mode, even before Cloudflare is connected. Such
    an app deploys and runs, and the OK message says "no domain yet - use Quick
    test link".
- **Disconnect:**
  - Stop and remove cloudflared and delete this tool's DNS records.
  - Delete the tunnel only if the owner says yes.
  - Remove `cloudflare.conf`.

### Tailscale
- **Install:** after a yes/no, run Tailscale's official install script
  (`https://tailscale.com/install.sh`). Then `tailscale up` runs in
  `run_visible`, so the owner can open the login link it prints.
- **Status:** machine name and tailnet DNS name from `tailscale status --json`
  (`.Self.DNSName`).
  - A note tells the owner that HTTPS certificates must be on in the Tailscale
    admin console (DNS > HTTPS Certificates).
  - If `tailscale serve` reports that HTTPS is off, its error is shown with that
    hint.
- **Per private app:** `tailscale serve --bg --https=<APP_TS_PORT>
  http://127.0.0.1:<APP_LOCAL_PORT>`. On remove or mode change:
  `tailscale serve --https=<APP_TS_PORT> off`.
- **URL:** `https://<DNSName without the trailing dot>:<APP_TS_PORT>`.

### Runner (per app)
- A system user `gh-runner` is created with home `/var/lib/gh-runner`. It is not
  in the docker group: it never runs docker itself.
- `/etc/sudoers.d/server-manager-deploy` is written once. It is checked with
  `visudo -cf` before it is moved into place:
  `gh-runner ALL=(root) NOPASSWD: <BASE_DIR>/server-manager.sh --deploy *`.
  - `--deploy` takes only the app name and checks it. Every path comes from
    `app.conf`.
- **Install:**
  1. Download the latest `actions/runner` release for the CPU (x64 or arm64)
     into `/opt/actions-runner/<app>`, owned by `gh-runner`.
  2. Run `config.sh --unattended --url https://github.com/<repo>
     --token <registration token> --name <hostname>-<app>
     --labels sm-<app> --replace` as `gh-runner`.
  3. Run `svc.sh install gh-runner` and `svc.sh start` as root.
  - The menu says where the token is: repo > Settings > Actions > Runners > New
    self-hosted runner. The token is valid for 1 hour.
- **Workflow file shown to copy** (Add app and Help):
  ```yaml
  name: deploy
  on:
    push:
      branches: [<branch>]
    workflow_dispatch:
  jobs:
    deploy:
      runs-on: [self-hosted, sm-<app>]
      concurrency: deploy-<app>
      steps:
        - uses: actions/checkout@v4
        - run: sudo <BASE_DIR>/server-manager.sh --deploy <app>
  ```
- **Remove:** `svc.sh stop` and `svc.sh uninstall`, then
  `config.sh remove --token <removal token>` if the owner pastes one. Otherwise
  the menu tells them to delete the offline runner in GitHub. Then delete the
  folder.

### Apps menu
- **Add app:** steps in order.
  1. Name, repo, branch, compose file name, service, container port.
  2. Mode:
     - public: hostname. Offered only when Cloudflare is connected; otherwise
       a note about the quick test link.
     - private: Tailscale must be installed; the port is picked.
     - none.
  3. Database: yes/no. On yes, the tool calls `db_create_user <app_> <app_>`.
     The app name with `-` turned to `_` must pass `db_valid_name`. It then
     writes `DATABASE_URL=postgresql://u:p@server-manager-postgres:5432/d` into
     `.env`. This needs PostgreSQL running (`db_need_running`).
  4. Runner: paste the registration token.
  5. Show the workflow file. Telegram gets `App added: <app>`.
- **Edit app:**
  - Change branch, service/port, mode or hostname, health path or database link.
    The tool then re-applies the online part (routes, DNS, serve).
  - Edit `.env` opens `nano` in `run_visible`, or `vi` when nano is missing.
  - Each change ends with "Deploy now?".
- **Remove app:**
  - Asks for a yes/no, then:
    - `compose down` (a second yes/no for deleting volumes, default no)
    - remove the routes, DNS or serve
    - remove the runner
    - delete the releases and the app's conf folder
  - The database is kept unless the owner says yes, with a note to back it up
    first.
  - Telegram gets `App removed: <app>`.

### Logs
- Deploy history: newest first, from `deploy-history.log`.
- Last deploy output of an app: `deploy-<app>.log`, already masked.
- App logs: `docker compose -p sm-<app> logs --tail 200`, masked, shown in
  `ui_text`.

### Telegram
Send through `alert_event` when `tg_load` works. Same ✅/❌ style as the Database
menu.
- OK messages: Deploy OK, Rollback OK, App added, App removed, Quick test link.
- FAILED messages: Deploy FAILED (with rolled-back / also FAILED / first-deploy
  wording), Rollback FAILED.
- Lines are masked. The text is cut at 4000 characters by `tg_send` already.

## Testing
- `tests/deploy_test.sh` follows the style of `db_test.sh`. It stubs `docker`,
  `curl`, `git`, `tailscale`, `ss`, `sudo` and `alert_event`/`tg_load`, and
  covers:
  - names and checks
  - override contents for each mode, with and without DB
  - deploy OK, failed then rolled back, failed rollback, first-deploy failure
  - the lock
  - masking
  - release trimming (the live and previous releases are never trimmed)
  - the ingress list built from every app
  - DNS that refuses to overwrite
  - the sudoers text
  - menu breadcrumbs and item lengths, through the existing static tests
- `tests/e2e_deploy.sh` runs against real Docker and is not part of `run.sh`. It
  covers:
  - a small sample app with a healthcheck: deploy, then a broken second version
    that rolls back
  - `--deploy` with a fake checkout folder, no runner and no cloud
- Cloudflare, Tailscale and the GitHub runner are checked by hand on a real
  server. A selftest script like `tests/selftest_database.sh` may follow.

## Left to the builder
- Exact menu wording within the existing style, and the help text.
- How the code is split into files inside `47-deploy/`.
- Exact JSON handling with jq. Retrying API calls once on network errors.
- How to find the latest runner version (the GitHub API `releases/latest` of
  `actions/runner` is fine).
- Whether `tailscale serve` accepts any port for `--https`; if it does not, pick
  ports from the ones it allows and say so in the plan.
