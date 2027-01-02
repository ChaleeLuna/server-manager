# shellcheck shell=bash
# =============================================================================
#  47-deploy/help.sh - help text for the Deploy menu
# =============================================================================

dp_help_text() {
    cat <<EOT
HOW A DEPLOY WORKS
  You push to the app's branch on GitHub. The app's runner on
  this server checks the code out and runs:
    sudo $(dp_base_dir)/server-manager.sh --deploy <app>
  The tool copies the code into a new release, builds the
  compose file, starts it and checks it: every service running
  (healthy, if it has a healthcheck) and the app's port
  answering, within 2 minutes.
  OK: the app goes online, Telegram says "Deploy OK".
  Not OK: the version before it starts again, Telegram says
  "Deploy FAILED ... rolled back". A failed build leaves the
  old version running.
  Telegram also shows the lines that say what went wrong
  (Telegram is set up in the Alerts menu). The whole output is
  kept: Logs > Failed deploys, the last 10 per app. Values
  from .env show as ***, other data in the app's log does not.

A NEW PROJECT IN ONE GO
  Apps > Create app makes a private GitHub repo from a
  template (React + FastAPI, React + Node.js, or several React
  sites + FastAPI), its database,
  runner and first deploy, and puts a Hello World page online.
  Then git clone it on your computer and go on from there.
  Ready first: PostgreSQL (Database menu) if you want one, and
  Cloudflare connected or Tailscale logged in.
  It asks for a GitHub fine-grained token each time and never
  saves it. The token can manage all your repos: keep it in a
  password manager and give it an end date.
  Stopped half way? Create app with the same name goes on.
  Remove app never deletes the GitHub repo.

ADDING A REPO THAT EXISTS
  Apps > Add app asks for the same GitHub token and shows your
  repos, branches, compose files, services and ports as lists.
  The runner is then installed without another token. Leave the
  token empty to type everything yourself.

STARTING FROM THE TEMPLATE
  The same by hand:
  1. GitHub: New repository, Repository template:
     web-app-template, web-app-template-node or
     web-app-template-multi. Name it with
     small letters, digits and - (e.g. shop): the name is also
     the app's name.
  2. Here: Apps > Add app, item From template.
  3. Push to main.
  AGENTS.md in the repo tells an AI how to work on it.

SEVERAL FRONTENDS IN ONE APP
  The template web-app-template-multi has the sites web and
  admin and one backend. Each site is public, private or none
  by itself: Apps > Edit app, item Mode and hostname. The site
  restarts then, and cannot be opened for a moment.
  - A site added to the repo later stays closed until you
    choose its mode there. Telegram tells you.
  - A site removed from the repo goes offline by itself. The
    main one (web) must stay.
  - One push deploys all of them. If one does not work, all go
    back to the version before.
  - Backend addresses under /api/internal/ answer only through
    a private site. That is no login: whoever can open the
    private site can use them.

CPU AND RAM LIMITS
  Apps > Edit app, item CPU and RAM limits, shows what each
  service uses and may use. A limit keeps one app from taking
  the whole server down.
  - It counts at once, without a restart, and stays after every
    deploy and rollback. It wins over a limit in the repo.
  - A service that needs more RAM than its limit is stopped by
    the system; Telegram tells you. Leave room above normal use.
  - Over the CPU limit it only gets slower.
  - Not limited: builds, and PostgreSQL (all apps share it).

WHAT TO PUT IN ANOTHER REPO
  - docker-compose.prod.yml (another name can be set per app).
  - .github/workflows/deploy.yml - get it from:
    Apps > Edit app, item Show workflow.
  - Keep data in a named volume (volumes: [data:/data]), not
    ./data: each release is a new folder, ./data starts empty.
  - Do not publish ports to the outside: the tool publishes the
    app's port on 127.0.0.1 itself. Docker ports skip the
    firewall.
  - Secrets go in the app's .env on this server, never in the
    repo: Deploy > Apps, item Edit .env. A change counts from the
    next deploy on.
  - List the names in .env.example in the repo: every deploy
    adds the ones .env does not have yet and never changes
    those it has. Passwords, keys and tokens are added empty;
    Telegram names them so you can fill them in.
  - Is it running? Apps > List apps.

GITHUB RUNNER
  Each app has its own runner (GitHub gives runners per repo).
  Add app gets its token by itself when you gave a GitHub
  token. By hand: GitHub: the repo / Settings / Actions / Runners /
  New self-hosted runner, the value after --token (1 hour).

CLOUDFLARE (public apps)
  1. Your domain must be in Cloudflare: buy it there, or point
     its nameservers to Cloudflare.
  2. Cloudflare: My Profile / API Tokens / Create Token /
     Custom token. Permissions:
       Account · Cloudflare Tunnel · Edit
       Zone · DNS · Edit
       Zone · Zone · Read
     Zone Resources: your domain(s).
  3. Paste it in Cloudflare, item Connect. The tool makes the
     tunnel, the DNS names and the routes. It never changes a
     DNS record it did not make.
  No domain yet? Cloudflare, item Quick test link, gives a
  temporary trycloudflare.com address (new on every start).

TAILSCALE (private apps)
  Install and log in under Tailscale. Turn on
  HTTPS Certificates in the Tailscale admin console (DNS page).
  Each private app gets
    https://<this server>.<tailnet>.ts.net:<port>

SAFETY
  Anyone who can push to these repos can run anything on this
  server (a compose file can ask Docker for anything). The same
  goes for anything a workflow runs, and for the gh-runner user.
  Keep the repos private, and:
  - turn on 2FA or a passkey for your GitHub account,
  - use only trusted actions in workflows (the tool's workflow
    uses only actions/checkout),
  - commit lock files (package-lock.json, poetry.lock, ...).
EOT
}

dp_help() { dp_help_text | ui_text "Deploy help"; }
