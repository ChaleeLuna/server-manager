# Lists instead of typing

**Why:** typing a repo, branch, service or time by hand is slow and easy to get wrong. When the
tool can know the possible answers, it shows them as a list.

## Rules
- A question whose answers can be known is a menu. The last item is always `...  Type it myself`.
- No list to show (no token, no network, nothing found): the old text box, as before.
- Every answer, chosen or typed, passes the same checks as before.
- Still typed: new names, passwords, tokens, `.env` values, search words, hosts to test, paths,
  and the words that confirm a delete or a restore.
- The GitHub token is asked each time, lives in a local variable and is never saved.

## Approaches
1. **Ask the token each time, then list (chosen).** Same token and same rule as Create app.
2. Save the token: fewer steps, but it can manage every repo. Refused earlier by the owner.
3. List only what is on the server already: no token, but cannot show a repo that was never added.

## Add app
Token (empty = type everything) -> repo -> app name (the repo's name is offered) -> branch ->
compose file -> service -> port -> the questions as before. *From template* lists only repos made
from our templates. With a token the runner's registration token is fetched too; if GitHub refuses,
it is asked for as before.

- Repos: GraphQL `viewer.repositories` (one call per 100, at most 500, archived ones left out).
- Services and ports: `docker compose config --no-interpolate` on the file; ports come from
  `ports`, `expose`, the address in the health check and the `EXPOSE` lines of the service's Dockerfile.
- Hostname: the domain is chosen, only the name in front of it is typed (`@` = the domain itself).

Edit app: service and port come from the release that runs now; branch asks for the token.

## Other menus
Database (database of a new user, newer PostgreSQL versions of the same major from Docker Hub,
backup times and keep counts), Server backup (schedule, backup files found on this server),
Alerts (limits, daily report, restore test), Security (ports in use, where a port may be reached
from, addresses with failed SSH logins, fail2ban values), Users (group, common modes, expiry,
password age), RAM, Docker and disk (sizes, folders), Language, Website (Tailscale accounts).
