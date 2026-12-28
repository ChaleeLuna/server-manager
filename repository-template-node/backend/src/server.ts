import { migrate } from "drizzle-orm/node-postgres/migrator";
import { buildApp } from "./app.ts";
import { db, pool } from "./db.ts";

// A failed migration stops the process, so server-manager puts the version before it back
if (db) await migrate(db, { migrationsFolder: "migrations" });

const app = buildApp(pool);
await app.listen({ host: "0.0.0.0", port: 8000 });

for (const signal of ["SIGTERM", "SIGINT"] as const) {
  process.once(signal, async () => {
    await app.close();
    await pool?.end();
    process.exit(0);
  });
}
