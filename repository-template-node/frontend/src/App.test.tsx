import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import App from "./App";

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

function answer(status: number, body: string) {
  vi.stubGlobal("fetch", async () => new Response(body, { status }));
}

test("shows the API and database state", async () => {
  answer(200, '{"status":"ok","database":"off"}');
  render(<App />);
  expect(screen.getByRole("heading").textContent).toBe("Hello World");
  expect(await screen.findByText("API: ok, database: off")).toBeTruthy();
});

test("says so when the database is down", async () => {
  answer(503, '{"status":"error","database":"down"}');
  render(<App />);
  expect(await screen.findByText("API: error, database: down")).toBeTruthy();
});

test("says so when the API does not answer", async () => {
  answer(502, "<html>Bad Gateway</html>");
  render(<App />);
  expect((await screen.findByRole("alert")).textContent).toBe("The API does not answer.");
});
