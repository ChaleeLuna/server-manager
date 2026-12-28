# Create app: a new project online from the menu, and a Node.js template

## Intent
From server-manager, one screen makes a new project that is already in production: a
GitHub repo, a Hello World page, its database, its containers, and its address through
Cloudflare or Tailscale. Work then continues on the owner's computer after `git clone`.

## Decisions (user)
- The menu creates the GitHub repo and the first deploy happens by itself.
- **The GitHub token is pasted every time and never stored.** (Rejected: keeping it on the
  server, where root would give away every repo of the account.)
- A second template to choose: **React (Vite) + Node.js**.

## Design
### Deploy > Apps > Create app
1. App name (also the repo name), then the GitHub token. Checked at once: who it belongs
   to, that the repo name is free, that the token can read the template.
2. Template, mode (hostname when public), database yes/no, then one summary to confirm.
   Nothing is made before that.
3. Steps, each printed: database and settings, repo (private), Dependabot alerts, runner,
   first deploy (its output is shown), address check.
4. End: the address and the `git clone` line. A public app with no domain is offered the
   quick test link.
- **Stopped half way:** says where and why, deletes nothing. The same name in Create app
  continues; steps already done are skipped. An app that was deployed is refused.
- **An existing repo** is used only when it came from one of the templates and the owner
  says yes.
- **Token:** in a shell variable for the length of the screen; not exported, logged, saved,
  or put on a command line. Fine-grained, all repositories: Administration write, Contents
  read, Actions write (Variables write when the tool is not in /opt/server-manager). A
  refusal shows the permission GitHub names.
- The first deploy uses the app's runner, so it proves the path every later push takes. The
  run GitHub starts for the new repo is used, or one is started.
- The repo belongs to the token's account; organisations are not offered.

### Templates
- `repository-template/` (FastAPI) stays where it is: moving it would break publishing.
  `repository-template-node/` is new, published as `web-app-template-node`.
- Same contract, so Deploy sees no difference: service `frontend`, port 8080,
  `/api/health`, backend at `api.internal:8000`.
- Node.js backend: Fastify, TypeScript run by Node itself, Drizzle ORM and migrations.
- Files that do not depend on the backend are identical in both; a test compares them.
  `AGENTS.md` holds the shared rules, `backend/AGENTS.md` what is special to the backend.
- The page says Hello World and shows the API and database state.

## Tasks
1. Node template and shared files; `check.sh` passes for both; e2e for both.
2. `github.sh` (API calls) and `create.sh` (the screen and steps), test first.
3. Menu, help, docs, CI, Dependabot, self-update list.
