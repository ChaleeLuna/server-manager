# CPU and RAM limits for apps - design

Date: 2027-01-02 · Status: approved by the owner in chat · Branch: `feat/app-limits`

**Why:** one app with a memory leak or a busy loop can take the whole server down with it. The RAM
menu can limit a container, but only until the next deploy makes a new one.

## What it does
- Menu `Deploy > Apps > Edit app > CPU and RAM limits`: every service of the running version with its
  limits and what it uses now. Pick one, choose RAM, choose CPU (or "none").
- Kept on the server (`app.conf`), written into every deploy and rollback. The repo does not change;
  if the repo sets a limit too, the server's value wins.
- Counts at once, without a restart or a deploy.
- Asks first when the RAM is less than the service uses now, or when the RAM limits of all apps
  together are more than the server has.
- Apps without limits: the files and commands stay exactly as before.

Not included: PostgreSQL (shared by all apps), builds, limits before the first deploy.

## Approaches
1. **Our own compose override + `docker update` (chosen).** Survives deploys, and counts at once.
2. Only the override: needs a restart of the service for each change.
3. Only in the repo's compose file: needs a commit, and the repo does not know the server's size.

## How
- `APP_LIMIT=<service>|<ram>|<cpu>` lines in `app.conf`, e.g. `backend|512m|0.5`; either may be empty.
  RAM is a whole number with m or g, at least 6m (Docker's minimum); CPU has at most 2 decimals.
- The override sets each value twice, as `mem_limit` / `cpus` and as `deploy.resources.limits`:
  compose refuses the file when the repo uses one form and the override the other with another value.
  `memswap_limit` = RAM, so the limit cannot be passed by swapping.
- CPU is written as at most the server's cores: Docker refuses more, and after a move to a smaller
  server the app could not be deployed.
- Change: under the deploy lock (10 s, then "a deploy is running"), `docker update` first; saved only
  when Docker accepted it.
- Taking a limit away: Docker ignores 0 on a running container. It gets the repo's own value, or
  else the size of the server (swap twice that: -1 is refused); the next deploy makes it truly unlimited.

Checked with real Docker (compose 5.6.1): both forms together, live change up and down, lifting.
