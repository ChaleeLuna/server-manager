# Backend: Node.js, Fastify, TypeScript, Drizzle ORM

Read `../AGENTS.md` first: its rules come before anything here.

| Path | What it is |
|---|---|
| `src/app.ts` | routes; every path starts with `/api` |
| `src/db.ts` | connection; `db` for queries, `null` without a database |
| `src/schema.ts` | tables |
| `src/server.ts` | migrates, then serves |
| `migrations/` | made by drizzle-kit, run by `src/server.ts` before serving |
| `src/*.test.ts` | tests, run by Node's own test runner |

Run from the repo's top folder; `docker compose up` must be running for the first two:

```sh
docker compose exec backend npm run db:generate -- --name add-orders   # after changing schema.ts; read the SQL
docker compose restart backend                                         # runs new migrations
docker compose run --rm --no-deps -v "$PWD/backend:/app" -v /app/node_modules backend npm install <package>
```

- Node runs the TypeScript files directly; there is no build step. So: imports end in `.ts`,
  types are imported with `import type` or `type`, and no `enum`, `namespace` or parameter
  properties. `tsc` only checks types.
- What runs in production belongs in `dependencies`; the rest in `devDependencies`, which the
  production image does not have.
- Vulnerabilities are looked up by `npm audit`. Update one package with the `npm install
  <package>@<version>` command above; never `npm audit fix --force`.
- `DATABASE_URL` may be missing: the app must still start.
