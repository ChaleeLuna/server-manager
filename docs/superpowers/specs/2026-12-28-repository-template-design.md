# Repository template: start a new web app that deploys with server-manager

## Intent
The owner runs many projects on one server. Starting a project should not mean
writing Dockerfiles, a compose file and a workflow again, or thinking about ports.
They pick a template when making the GitHub repo, add the app on the server, push,
and it is online. An AI assistant can later change the template, or do its security
updates, from what is written in Git.

## Decisions (user)
- The template lives in a new folder in server-manager: `repository-template/`.
- It is used as a **GitHub template repo** (New repository > Repository template).
- Stack: **React (Vite) + Python FastAPI**.
- Git holds instructions an AI can read to change the template and to do its
  security updates.

## Goals / non-goals / anti-goals
- Goals:
  - A repo made from the template deploys with **no file edited**.
  - Many such apps run side by side without mixing ports, names or data.
  - Security updates arrive as pull requests, are checked, and have a written routine.
- Non-goals: other stacks; Traefik or a shared nginx; login, UI kit or sample
  business features; the server creating GitHub repos; automatic merging of updates;
  pushing template changes into projects that already exist.
- Anti-goals:
  - One app's frontend reaching another app's backend.
  - Pull request code running on the owner's server before it is merged.
  - A deploy reported OK while the backend or its database is down.
  - The new folder stopping server-manager from updating itself.

## Approaches
- **Chosen: GitHub template repo + "From template" in Add app.** No extra script or
  GitHub credential. Cost: the folder is published to a second repo after changes.
- A script on the Mac that copies and renames: one command, but needs this repo and
  `gh` on every computer.
- The server creates the repo: one menu, but keeps a powerful GitHub token on the server.

Traefik was dropped: Deploy already gives one tunnel per server, a route per app and
ports on 127.0.0.1 only.

## Design

### How a request travels
```
Cloudflare Tunnel or Tailscale -> frontend (nginx :8080)
                                    /      React files
                                    /api/  -> backend (FastAPI :8000) -> PostgreSQL
```
Deploy exposes one service per app, so the frontend is the only way in. One domain,
no CORS.

### Files
```
repository-template/
  README.md                  for people (Thai): start, develop, deploy
  AGENTS.md                  for AI: map, rules, how to change, security updates
  CLAUDE.md                  one line: @AGENTS.md
  CHANGELOG.md               template versions; what an existing project must copy
  docker-compose.prod.yml    what the server runs
  docker-compose.yml         development, with hot reload and its own PostgreSQL
  .env.example  .gitignore
  scripts/check.sh           every check in one command (AI, people and CI)
  .github/workflows/deploy.yml   push to main -> server-manager --deploy
  .github/workflows/check.yml    pull requests and weekly, on GitHub's machines
  .github/dependabot.yml
  frontend/                  Vite + React + TypeScript, nginx config, Dockerfile, test
  backend/                   FastAPI, SQLAlchemy, Alembic, Dockerfile, tests, uv.lock
```

### Production compose
- No `ports:`, `container_name`, project name or relative data mounts. The tool adds
  the port and networks.
- When an app has a database, Deploy joins **all** its services to the shared network
  `server-manager-db`. Compose service names are visible there, so a plain `backend`
  could resolve to another project's backend. The backend therefore gets the alias
  `api.internal` on the app's `default` network only, and nginx uses that name.
- nginx looks the name up again while running, so a recreated backend is found.
- `.env` goes to the backend only, and is optional.
- Both containers run as a non-root user, with `no-new-privileges`, health checks and
  `restart: unless-stopped`.

### Database
- Optional: with no `DATABASE_URL` the app starts and works without one.
- The tool's `postgresql://` address is used as it is given.
- Alembic migrations run before the backend starts. A failed migration fails the
  deploy, which rolls back the code. It does **not** undo a migration that ran, so
  AGENTS.md requires migrations the previous version can live with.
- `/api/live`: the process is up (container health check).
- `/api/health`: also checks the database when set; 503 on failure (deploy check).

### Workflows
- `deploy.yml` takes the app name from the repo name, so it needs no editing:
  - runner labels `[self-hosted, sm-<repo name>]`, one deploy at a time;
  - tool folder `/opt/server-manager`, or the repo variable `SERVER_MANAGER_DIR`;
  - skipped in the template repo itself.
- `check.yml` runs `scripts/check.sh` on GitHub-hosted machines, never on the server:
  tests, type check, image builds, compose check, `npm audit`, `pip-audit`.
- Only GitHub's own actions are used, pinned to a commit.

### Add app in server-manager
```
Add app
  template  From template - a repo made from web-app-template
  other     Other repo - answer every setting
```
- "From template" asks for the repo, uses its name as the app name, and fills in:
  branch `main`, `docker-compose.prod.yml`, service `frontend`, port `8080`, health
  path `/api/health`. Mode, database and runner are asked as today.
- A repo name that is not a valid app name (small letters, digits, `-`, at most 31)
  is refused with the reason.
- It does not show a workflow to copy. If the tool is not in `/opt/server-manager`,
  it says which repo variable to set.
- The first deploy waits on GitHub until the runner is installed, then starts.
- "Other repo" is today's flow, unchanged. Help gets a short section.

### Security updates
- Dependabot opens grouped weekly pull requests for npm, Python, Docker base images
  and GitHub Actions. The owner merges; merging deploys, and a bad version rolls back.
- Lock files are committed and base images use fixed versions.
- AGENTS.md has the routine for an AI: read the open alerts and audits, update the
  smallest safe step, read release notes for major versions, run `scripts/check.sh`,
  record it in CHANGELOG.md, and never silence a finding without a written reason.
- Dependabot alerts are a GitHub setting that a template does not copy; README lists
  it as a one-time step per repo.

### Keeping the template itself up to date
- `repository-template/` in server-manager is the only source. The GitHub template
  repo is a published copy; nothing is merged there.
- server-manager gets `.github/dependabot.yml` and a workflow that runs the template's
  `scripts/check.sh`.
- `docs/repository-template.md` tells an AI or a person how to change, check, version
  and publish it (`git subtree push --prefix=repository-template ...`).
- A project made earlier is a copy and does not change by itself. CHANGELOG.md gives
  each version's steps, so an AI working in a project can apply them.
- Self-update refuses folders it does not know: `repository-template` and `.github`
  are added to its known list in the same release.

### Tests
- Bash tests: "From template" values, bad repo names, the folder hint, self-update
  accepting the new entries.
- Template: `scripts/check.sh`, plus two copies run together with a shared database
  network to prove each frontend reaches only its own backend.

## Builder's calls
TypeScript, Alembic, a Thai README, English AI docs, a private GitHub repo named
`web-app-template`, and exact package versions (current stable when built).
Creating and pushing that GitHub repo needs the owner's yes at the end.
