import { drizzle } from "drizzle-orm/node-postgres";
import pg from "pg";
import * as schema from "./schema.ts";

export type Queryable = { query(sql: string): Promise<unknown> };

const url = process.env.DATABASE_URL;

/** null when DATABASE_URL is not set: the app then runs with no database */
export const pool = url
  ? new pg.Pool({ connectionString: url, connectionTimeoutMillis: 3000 })
  : null;

// An idle connection that breaks must not stop the process; the next query reconnects
pool?.on("error", (error) => console.error("database connection lost:", error.message));

/** use in a route: await db!.select().from(schema.orders) */
export const db = pool ? drizzle(pool, { schema }) : null;

export async function databaseState(database: Queryable | null): Promise<"off" | "ok" | "down"> {
  if (!database) return "off";
  try {
    await database.query("SELECT 1");
    return "ok";
  } catch {
    return "down";
  }
}
