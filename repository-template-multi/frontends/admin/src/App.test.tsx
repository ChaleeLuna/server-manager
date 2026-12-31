import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import App from "./App";

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

type Answer = [status: number, body: string];

function answers(health: Answer, internal: Answer) {
  vi.stubGlobal("fetch", async (url: string) => {
    const [status, body] = url === "/api/internal/hello" ? internal : health;
    return new Response(body, { status });
  });
}
const ok: Answer = [200, '{"status":"ok","database":"off"}'];

test("shows the API state and the internal message", async () => {
  answers(ok, [200, '{"message":"internal"}']);
  render(<App />);
  expect(screen.getByRole("heading").textContent).toBe("Admin");
  expect(await screen.findByText("API: ok, database: off")).toBeTruthy();
  expect(await screen.findByText("Internal API: internal")).toBeTruthy();
});

test("says so when the site is not private", async () => {
  answers(ok, [404, "<html>Not Found</html>"]);
  render(<App />);
  expect(await screen.findByText("Internal API: closed, this site is not private")).toBeTruthy();
});

test("says so when the API does not answer", async () => {
  answers([502, "<html>Bad Gateway</html>"], [502, "<html>Bad Gateway</html>"]);
  render(<App />);
  expect((await screen.findByRole("alert")).textContent).toBe("The API does not answer.");
});
