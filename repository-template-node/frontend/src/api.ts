export type Health = { status: string; database: string };

// Same address as the page: nginx (or Vite in development) sends /api/ to the backend.
export async function getHealth(): Promise<Health> {
  const reply = await fetch("/api/health");
  return reply.json(); // 503 also carries the state; an nginx error page is not JSON and throws
}
