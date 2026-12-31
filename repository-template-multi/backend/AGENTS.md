# Backend: Python, FastAPI, SQLAlchemy, Alembic

Read `../AGENTS.md` first: its rules come before anything here.

| Path | What it is |
|---|---|
| `app/main.py` | routes; new ones go on `api` (every site) or `internal` (private sites only) |
| `app/db.py` | connection; `get_session` for routes |
| `app/models.py` | tables |
| `migrations/versions/` | Alembic migrations, run by `start.sh` before serving |
| `tests/` | pytest |

Run from the repo's top folder; `docker compose up` must be running for the first two:

```sh
docker compose exec backend alembic revision --autogenerate -m "add orders"   # after changing models.py; read the result
docker compose exec backend alembic upgrade head
docker compose run --rm --no-deps backend uv add <package>
docker compose run --rm --no-deps backend uv lock --upgrade-package <package>  # update one package
```

- The API pages are at http://localhost:8000/api/docs, in development only (`API_DOCS`).
- Vulnerabilities are looked up by `pip-audit`; its own version is `PIP_AUDIT` in
  `scripts/check.sh`.
- `DATABASE_URL` may be missing: the app must still start.
