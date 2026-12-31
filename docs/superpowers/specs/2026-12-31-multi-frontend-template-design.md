# Multi-frontend template: one repo, several websites, each public or private

## Intent
One project often needs a site for customers and a site for the team, on the same data.
Today an app in Deploy has exactly one frontend and one address. A new template holds
several frontends and at most one backend, and each frontend is public (Cloudflare),
private (Tailscale) or none on its own.

"I think" the main use is a customer site plus an internal admin site; the owner has not
said so, only approved a design that says it.

## Decisions (approved by the user, 2026-12-31)
- Internal API routes live under `/api/internal/`. A public frontend always answers 404 there.
- The template starts with two frontends, `web` and `admin`, and one optional backend.
- Create app asks the mode of each frontend. Edit app changes one at a time.
- Modes are kept on the server, not in the repo.
- A frontend added to the repo later is not reachable by anyone until a mode is chosen.
- One push deploys everything; if one part fails its check, everything rolls back.
- Status and Telegram show every address.
- React + Python FastAPI first. Node.js later.
- Existing apps and templates keep working with nothing to change.

## Goals / non-goals / anti-goals
- Non-goals: login or roles; more than one backend; a separate repo per frontend; sharing
  code between frontends; a Node.js version; several frontends for "Other repo" apps.
- Anti-goals:
  - An internal route reachable through a public address, even for a moment during a change.
  - A new frontend going online because nobody chose a mode.
  - An old `app.conf` read differently than before.

## Approaches
- **Chosen: one app with several frontends.** One repo, runner, release, rollback and
  database, which is what a shared backend needs. Cost: Deploy must learn about more than
  one address per app.
- One app per frontend, from the same repo: little change in Deploy, but every push makes
  several deploys, and a rollback of one leaves the others on different code.
- One nginx that serves every site by hostname: one container, but public and private share
  a front door, so one configuration mistake exposes the private site.

## Design

### The repo: `repository-template-multi/`, published as `web-app-template-multi`
```
frontends/web/      React, nginx, Dockerfile     dev http://localhost:5173
frontends/admin/    the same, its own page       dev http://localhost:5174
backend/            FastAPI, as in repository-template, plus /api/internal/
docker-compose.prod.yml   services: web, admin, backend
```
- Each frontend carries a label with its port and health path. This is how Deploy knows
  that a service is a frontend:
  `labels: { server-manager.frontend: "8080/api/health" }`
- Adding a frontend: copy a folder, add its service with the label. README and AGENTS.md
  give the steps.
- Without a backend: delete `backend/` and its service, and change the labels to `8080/`.
  `scripts/check.sh` must pass in that form too.

### Keeping internal routes internal
- Deploy gives each frontend `FRONTEND_ACCESS=public|private|none` in the override file.
- nginx passes `/api/internal` on only when the value is exactly `private`. Any other value,
  or none at all, answers 404. The match ignores case and is made on the decoded path.
- Development and `check.sh` set the value themselves; `check.sh` tests both cases.
- This limits who can reach a route. It is not a login: anyone in the tailnet who can open
  the private site can call it. AGENTS.md says so.

### Settings on the server
- `app.conf` keeps its present keys for the main frontend (`web`).
- Each further frontend is one more line, and `dp_app_load` reads these into a list:
  `APP_SITE=<service>|<port>|<mode>|<host>|<ts port>|<local port>|<health path>`
- Every field is checked like its present key; a bad line is ignored.
- Free port, "hostname already used" and "who uses this Tailscale port" look at these too.
- Backup already copies the folder. Its to-do list must notice a private further frontend.

### Deploy
- Reads the labels of the release. A new labelled service is saved with mode `none`, gets a
  local port, and is named in the output and Telegram. No labels: works as today.
- A frontend that left the repo goes offline (DNS, route or Tailscale port) after the new
  version is healthy, not before. The main frontend must stay.
- The override gives each frontend its port on 127.0.0.1, its mode, and, when public, the
  tunnel network. `web` keeps the alias `app-<app>`; the others get
  `app-<app>.<service>.internal` (an app name cannot hold a dot, so this is never another app's name;
  `.internal` keeps Docker from asking public DNS for it).
- The health check asks every frontend. Rollback uses the labels of the older release.

### Changing a mode
1. Build the running release again (a failed build may have left newer images). Take the old
   address offline, a quick test link too. If Cloudflare refuses, stop: the
   frontend keeps its old mode.
2. Save, write the override, restart the running release and check it.
3. Only then put the new address online. If step 2 fails it stays offline, and says so.

### Screens
- Create app: a third template, then one mode question per frontend, then one summary.
- Add app > From template: asks which kind of template when GitHub cannot tell.
- Edit app: with several frontends, "Mode and hostname" first asks which one.
- Quick test link: asks which public frontend.
- App status, the website and the deploy messages list `<frontend> <mode> <address>`.

### Tests
- `deploy_test.sh`: settings, override, routes, health, mode order, new and removed
  frontends, and that an app without `APP_SITE` gives the same output as before.
- Template: `scripts/check.sh` with and without a backend.
- `e2e_template.sh` for the new template: public gets 404 on internal routes, private does not.
- CI, Dependabot, `template_test.sh` and self-update's list of known folders include it.
  Self-update checks the installed folder, not the new release, so older versions can update.

## Builder's calls
The label, the `APP_SITE` line, the alias form, `FRONTEND_ACCESS` and the folder name.
Creating and publishing the GitHub repo needs the owner's yes at the end.
