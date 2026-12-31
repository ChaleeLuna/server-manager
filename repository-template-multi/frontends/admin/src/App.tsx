import { useEffect, useState } from "react";
import { getHealth, getInternal, type Health } from "./api";

export default function App() {
  const [health, setHealth] = useState<Health>();
  const [internal, setInternal] = useState<string>();
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    getHealth().then(setHealth, () => setFailed(true));
    getInternal().then(
      (message) => setInternal(message ?? "closed, this site is not private"),
      () => setFailed(true),
    );
  }, []);

  return (
    <main>
      <h1>Admin</h1>
      {failed && <p role="alert">The API does not answer.</p>}
      {!failed && !health && <p>Loading…</p>}
      {health && <p>{`API: ${health.status}, database: ${health.database}`}</p>}
      {internal && <p>{`Internal API: ${internal}`}</p>}
    </main>
  );
}
