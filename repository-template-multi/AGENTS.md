# Instructions for AI assistants

Several websites (React) on one API backend, deployed together by **server-manager** to one server
that runs many such apps. Each site is public, private (Tailscale) or none on its own. Read this before changing anything. **Read `backend/AGENTS.md` as well**: it has the backend's
files, commands and update steps. People read README.md (Thai); answer the
owner in the language they write in.

This file is copied into every project made from the template. If the repo is a project
(not the template), "the template" below means the version it was made from: the newest
heading in CHANGELOG.md.

## Map

| Path | What it is |
|---|---|
| `frontends/<name>/src/` | one React app per site: `web` (the main one) and `admin`. `api.ts` holds every call to the backend |
| `frontends/<name>/nginx/default.conf.template` | the only way into that site: serves the page, sends `/api/` to the backend, closes `/api/internal`. Keep it the same in every site |
| `backend/` | the API, all routes under `/api`; see `backend/AGENTS.md` |
| `backend/migrations/` | database migrations, run when the backend starts |
| `docker-compose.prod.yml` | what the server runs |
| `docker-compose.yml` | development only |
| `scripts/check.sh` | every check; also what CI runs |
| `.github/workflows/deploy.yml` | push to `main` deploys |
| `.github/workflows/check.yml` | pull requests and weekly |

Request path: Cloudflare Tunnel (public) or Tailscale (private) -> the site's own nginx (8080) ->
`/api/` -> `backend` (8000) -> PostgreSQL shared by the server, one database per app.

## Who can open what

- **The mode of a site is not in this repo.** The owner chooses it on the server: Deploy > Apps >
  Edit app, item Mode and hostname. server-manager passes it to the site as `FRONTEND_ACCESS`.
- **`/api/internal/...` answers on private sites only.** Everywhere else nginx says 404. Put a route
  there (router `internal`) when only the private site needs it.
- **That is no login.** Whoever can open the private site can call it. Routes under `/api/` can be
  called by everyone who can open any site, whichever page uses them: check rights in the backend.
- Everything in a public site's files is public, also code of a page nobody links to.

## Commands

Only Docker is needed; do not install Node or Python packages on the host.

```sh
scripts/check.sh                # run before every commit; exit 0 = good
docker compose up --build       # development: web :5173, admin :5174, API :8000 (nothing is closed here)
```

Add or update a package of one site (this keeps the lock file right):

```sh
docker compose run --rm --no-deps -v "$PWD/frontends/web:/app" -v /app/node_modules web npm install <package>
```

## Add, remove

**Another site** (`docs` as the example; small letters, digits, `-`):
1. Copy `frontends/web` to `frontends/docs`; change the name in `package.json` and
   `package-lock.json` (twice) and the title in `index.html`.
2. Copy the service `web` in `docker-compose.prod.yml` to `docs`, with its label and the new folder;
   the same in `docker-compose.yml`, with a free port (5175).
3. `scripts/check.sh`. After the deploy nobody can open it until the owner chooses its mode.

**Remove a site:** delete its folder and both services. The next deploy takes its address offline.
`web` must stay: it is the app's main site.

**No backend:**
1. Delete `backend/`, and the service `backend` in `docker-compose.prod.yml`.
2. In `docker-compose.yml` delete the services `backend` and `db`, and `volumes:` at the end.
3. Change every label to `"8080/"`: `/api/health` no longer exists.
4. In `.github/dependabot.yml` delete the `uv` part and `/backend`.
5. Remove the API calls from the pages.

## Rules

Breaking one of these breaks a deploy, or another app on the same server.

1. **Keep the contract with server-manager:** file `docker-compose.prod.yml`, branch `main`, main
   site `web`, and on every site the label `server-manager.frontend: "<port><health path>"`, e.g.
   `"8080/api/health"`. The service is named like its folder in `frontends/`.
2. **No `ports:`, `container_name:`, `network_mode:` or top-level `name:`** in
   `docker-compose.prod.yml`. server-manager adds the port on 127.0.0.1. Docker ports skip
   the server's firewall, and fixed names collide between apps.
3. **Between services use an alias that ends in `.internal`** on the `default` network, like
   `api.internal`. Never use a plain service name (`backend`, `redis`): with a database, all
   apps on the server share a network and the name may reach another project.
4. **Data goes in a named volume or the database**, never `./folder`: each deploy is a new
   folder, so it would start empty.
5. **Every backend route starts with `/api`,** internal ones with `/api/internal`. nginx sends
   nothing else there. Do not loosen the `/api/internal` block or give `FRONTEND_ACCESS` a value in
   a compose file, a Dockerfile (`none` stays) or `.env`.
6. **`/api/health` must fail when the app cannot work.** It decides between keeping a deploy
   and rolling back. `/api/live` must not depend on anything else.
7. **Migrations must suit the version before them.** A rollback restores code, not the
   database. Add first; remove or rename a column in a later deploy, when no running code
   uses it. Never edit a migration that is already on `main`.
8. **Secrets** live only in the app's `.env` on the server (Deploy > Apps > Edit app >
   Edit .env). Never in Git, an image, a log or `frontends/` (also not in a private site).
   List new names in `.env.example`, without a comment sign: each deploy adds the missing ones
   to the server's `.env` and never changes values there. Leave secrets empty in it.
9. **Never use `self-hosted` in a workflow that runs on pull requests**, and use only
   `actions/*` actions pinned to a commit. The server's runner can become root.
10. The client's address in `X-Forwarded-For` can be faked: do not use it for access control.

## Making a change

1. Write or change a test first (`frontends/*/src/*.test.tsx`; the backend's are named in
   `backend/AGENTS.md`).
2. Make the change. Keep it small and follow the code around it.
3. Run `scripts/check.sh`.
4. Work on a branch and open a pull request. **A push to `main` goes live**, so push or merge
   there only when the owner says so.

## Security updates

Do this when asked for a security update, when the weekly check fails, or when Dependabot
opens a pull request.

1. **Look.** Run `scripts/check.sh`; it looks up known vulnerabilities in every lock file.
   Read the open ones on GitHub too:
   `gh pr list --author "app/dependabot"` and
   `gh api "repos/{owner}/{repo}/dependabot/alerts?state=open"`.
2. **Decide the order:** known to be exploited or reachable from a request first, then high,
   then the rest. Packages used only in development come last.
3. **Update by the smallest step that fixes it:**
   - Frontends, each one: the `npm install <package>@<version>` command above. For a package that another
     one brings in: `npm update <package>`, then `overrides` in `package.json` as a last resort.
     Never `npm audit fix --force`.
   - Backend: see `backend/AGENTS.md`.
   - Images: the exact tags in every `frontends/*/Dockerfile` and `backend/Dockerfile`. Never `latest`.
     An image named twice in a file keeps the same tag in both places.
   - Actions: the full commit of the release, with its version in a comment.
   - PostgreSQL: the server's own comes from server-manager (Database > Upgrade). The
     tag here is for development and checks; keep the same major version as the server.
4. **For a new major version,** read its release notes, say what changes, and do it in a pull
   request of its own.
5. **Check:** `scripts/check.sh` must exit 0. Do not lower the audit level, skip a test or
   ignore a finding to get there. If there is no fix yet, say so: name the finding, whether
   this app can be hit by it, and what would reduce the risk. Only with the owner's yes add an
   ignore for that one ID, with the reason and a date to look again.
6. **Record** it: in the template, a new version in `CHANGELOG.md`; in a project, the pull
   request text (what was fixed, IDs, versions from and to).
7. After the merge, server-manager deploys, checks, and rolls back by itself on failure. The
   result comes on Telegram and in the `deploy` workflow.

Also look, about every three months: are the language, Node and nginx versions still supported;
are the container settings in `docker-compose.prod.yml` (`no-new-privileges`, `cap_drop`,
non-root users) still there; is any secret in Git.

## Template updates

- **In a project:** a project is a copy and gets nothing from the template by itself. Compare
  the newest version in this repo's `CHANGELOG.md` with the template's, then apply the
  "For existing projects" steps of each newer version, oldest first, keeping the project's own
  changes. Copy those changelog entries over as well.
- **In the template:** do not edit the GitHub template repo. Its source is
  `repository-template-multi/` in the server-manager repo; `docs/repository-template.md` there says
  how to change and publish it.
