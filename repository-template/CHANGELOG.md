# Template versions

Newest first. Each version says what an existing project must do to get it.

## 1.1.0 - 2026-12-28

The start page says Hello World. What is special to the backend moved from `AGENTS.md` to
`backend/AGENTS.md`. The audits in `scripts/check.sh` are named after the part they check.

For existing projects (nothing here changes how the app runs):
1. Copy `scripts/check.sh`, `AGENTS.md`, `backend/AGENTS.md` and `backend/CLAUDE.md` from the
   template. Keep rules the project added to its own `AGENTS.md`.

## 1.0.0 - 2026-12-28

First version: React 19, Vite 8, FastAPI, SQLAlchemy 2.1, Alembic, Python 3.14, Node 26
(build only), nginx 1.30.

For existing projects: nothing.
