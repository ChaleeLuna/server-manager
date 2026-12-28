# Instructions for AI assistants

A web app (React + FastAPI) deployed by **server-manager** to one server that runs many
such apps. Read this before changing anything. People read README.md (Thai); answer the
owner in the language they write in.

This file is copied into every project made from the template. If the repo is a project
(not the template), "the template" below means the version it was made from: the newest
heading in CHANGELOG.md.

## Map

| Path | What it is |
|---|---|
| `frontend/src/` | React app. `api.ts` holds every call to the backend |
| `frontend/nginx/default.conf` | the only way in: serves the page, sends `/api/` to the backend |
| `backend/app/main.py` | FastAPI routes, all under `/api` |
| `backend/app/db.py`, `backend/app/models.py` | database connection, tables |
| `backend/migrations/` | Alembic migrations, run by `backend/start.sh` before serving |
| `docker-compose.prod.yml` | what the server runs |
| `docker-compose.yml` | development only |
| `scripts/check.sh` | every check; also what CI runs |
| `.github/workflows/deploy.yml` | push to `main` deploys |
| `.github/workflows/check.yml` | pull requests and weekly |

Request path: Cloudflare Tunnel or Tailscale -> `frontend` (nginx, 8080) -> `/api/` ->
`backend` (8000) -> PostgreSQL shared by the server, one database per app.

## Commands

Only Docker is needed; do not install Node or Python packages on the host.

```sh
scripts/check.sh                # run before every commit; exit 0 = good
docker compose up --build       # development: http://localhost:5173, API pages :8000/api/docs
docker compose exec backend alembic revision --autogenerate -m "add orders"
docker compose exec backend alembic upgrade head
```

Add or update packages (this keeps the lock files right):

```sh
docker compose run --rm --no-deps -v "$PWD/frontend:/app" -v /app/node_modules frontend npm install <package>
docker compose run --rm --no-deps backend uv add <package>
```

## Rules

Breaking one of these breaks a deploy, or another app on the same server.

1. **Keep the contract with server-manager:** file `docker-compose.prod.yml`, service
   `frontend`, port `8080`, health path `/api/health`, branch `main`. Its settings for this
   app were filled in from these values.
2. **No `ports:`, `container_name:`, `network_mode:` or top-level `name:`** in
   `docker-compose.prod.yml`. server-manager adds the port on 127.0.0.1. Docker ports skip
   the server's firewall, and fixed names collide between apps.
3. **Between services use an alias that ends in `.internal`** on the `default` network, like
   `api.internal`. Never use a plain service name (`backend`, `redis`): with a database, all
   apps on the server share a network and the name may reach another project.
4. **Data goes in a named volume or the database**, never `./folder`: each deploy is a new
   folder, so it would start empty.
5. **Every backend route starts with `/api`.** nginx sends nothing else there.
6. **`/api/health` must fail when the app cannot work.** It decides between keeping a deploy
   and rolling back. `/api/live` must not depend on anything else.
7. **Migrations must suit the version before them.** A rollback restores code, not the
   database. Add first; remove or rename a column in a later deploy, when no running code
   uses it. Never edit a migration that is already on `main`.
8. **Secrets** live only in the app's `.env` on the server (Deploy > Apps > Edit app >
   Edit .env). Never in Git, an image, a log or `frontend/` (everything there is public).
   List new names, without values, in `.env.example`.
9. **Never use `self-hosted` in a workflow that runs on pull requests**, and use only
   `actions/*` actions pinned to a commit. The server's runner can become root.
10. The client's address in `X-Forwarded-For` can be faked: do not use it for access control.

## Making a change

1. Write or change a test first (`backend/tests/`, `frontend/src/*.test.tsx`).
2. Make the change. Keep it small and follow the code around it.
3. Run `scripts/check.sh`.
4. Work on a branch and open a pull request. **A push to `main` goes live**, so push or merge
   there only when the owner says so.

## Security updates

Do this when asked for a security update, when the weekly check fails, or when Dependabot
opens a pull request.

1. **Look.** Run `scripts/check.sh`; it runs `npm audit` (high and critical) and `pip-audit`.
   Read the open ones on GitHub too:
   `gh pr list --author "app/dependabot"` and
   `gh api "repos/{owner}/{repo}/dependabot/alerts?state=open"`.
2. **Decide the order:** known to be exploited or reachable from a request first, then high,
   then the rest. Packages used only in development come last.
3. **Update by the smallest step that fixes it:**
   - Frontend: the `npm install <package>@<version>` command above. For a package that another
     one brings in: `npm update <package>`, then `overrides` in `package.json` as a last resort.
     Never `npm audit fix --force`.
   - Backend: `uv lock --upgrade-package <package>`, run like `uv add` above.
   - Images: the exact tags in `frontend/Dockerfile` and `backend/Dockerfile`. Never `latest`.
     `python` is there twice; keep both the same.
   - Actions: the full commit of the release, with its version in a comment.
   - `pip-audit` itself: `PIP_AUDIT` in `scripts/check.sh`.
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

Also look, about every three months: is the Python, Node and nginx version still supported;
are the container settings in `docker-compose.prod.yml` (`no-new-privileges`, `cap_drop`,
non-root users) still there; is any secret in Git.

## Template updates

- **In a project:** a project is a copy and gets nothing from the template by itself. Compare
  the newest version in this repo's `CHANGELOG.md` with the template's, then apply the
  "For existing projects" steps of each newer version, oldest first, keeping the project's own
  changes. Copy those changelog entries over as well.
- **In the template:** do not edit the GitHub template repo. Its source is
  `repository-template/` in the server-manager repo; `docs/repository-template.md` there says
  how to change and publish it.
