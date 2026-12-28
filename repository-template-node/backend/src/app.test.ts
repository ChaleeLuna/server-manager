import assert from "node:assert/strict";
import { test } from "node:test";
import { buildApp } from "./app.ts";

const works = { query: async () => ({}) };
const broken = {
  query: async () => {
    throw new Error("connection refused");
  },
};

test("live needs no database", async () => {
  const reply = await buildApp(broken).inject("/api/live");
  assert.equal(reply.statusCode, 200);
  assert.deepEqual(reply.json(), { status: "ok" });
});

test("health without a database", async () => {
  const reply = await buildApp(null).inject("/api/health");
  assert.equal(reply.statusCode, 200);
  assert.deepEqual(reply.json(), { status: "ok", database: "off" });
});

test("health with a working database", async () => {
  const reply = await buildApp(works).inject("/api/health");
  assert.equal(reply.statusCode, 200);
  assert.deepEqual(reply.json(), { status: "ok", database: "ok" });
});

test("health fails when the database is down", async () => {
  const reply = await buildApp(broken).inject("/api/health");
  assert.equal(reply.statusCode, 503);
  assert.deepEqual(reply.json(), { status: "error", database: "down" });
});
