import { useEffect, useState } from "react";
import { getHealth, type Health } from "./api";

export default function App() {
  const [health, setHealth] = useState<Health>();
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    getHealth().then(setHealth, () => setFailed(true));
  }, []);

  return (
    <main>
      <h1>Hello World</h1>
      {failed && <p role="alert">The API does not answer.</p>}
      {!failed && !health && <p>Loading…</p>}
      {health && (
        <p>
          {`API: ${health.status}, database: ${health.database}`}
        </p>
      )}
    </main>
  );
}
