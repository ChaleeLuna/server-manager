import Fastify from "fastify";
import { databaseState, type Queryable } from "./db.ts";

// nginx sends only /api/ here, so every route starts with /api
export function buildApp(database: Queryable | null) {
  const app = Fastify({
    logger: process.env.NODE_ENV === "production",
    trustProxy: true, // only nginx talks to this port; X-Forwarded-Proto gives the real scheme
  });

  // The process answers. Used by the container's health check.
  app.get("/api/live", { logLevel: "warn" }, async () => ({ status: "ok" }));

  // The app can do its work. Used by server-manager after every deploy.
  app.get("/api/health", { logLevel: "warn" }, async (_request, reply) => {
    const state = await databaseState(database);
    if (state === "down") return reply.code(503).send({ status: "error", database: state });
    return { status: "ok", database: state };
  });

  return app;
}
