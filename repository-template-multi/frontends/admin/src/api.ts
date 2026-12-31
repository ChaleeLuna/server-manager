export type Health = { status: string; database: string };

// Same address as the page: nginx (or Vite in development) sends /api/ to the backend.
export async function getHealth(): Promise<Health> {
  const reply = await fetch("/api/health");
  return reply.json(); // 503 also carries the state; an nginx error page is not JSON and throws
}

// Routes under /api/internal/ answer on a private site only; undefined = closed here.
export async function getInternal(): Promise<string | undefined> {
  const reply = await fetch("/api/internal/hello");
  if (reply.status === 404) return undefined;
  const body: { message: string } = await reply.json();
  return body.message;
}
