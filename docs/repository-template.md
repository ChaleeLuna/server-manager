# Maintaining the repository template

For an AI or a person changing the template. `repository-template/` here is the **only
source**. The GitHub repo `web-app-template` is a published copy, marked as a template
repo; new projects are made from it. Do not commit or merge there: publishing would fail.

Read `repository-template/AGENTS.md` first: its rules hold for the template too, and it has
the security update routine.

## What depends on what

| If you change | also change |
|---|---|
| service name, port, health path, compose file, branch | `dp_add_from_template` in `lib/modules/47-deploy/apps.sh`, its test, and rule 1 in `AGENTS.md` |
| the tool's default folder in `deploy.yml` | `DP_TEMPLATE_DIR` in `lib/modules/47-deploy/config.sh` |
| how Deploy writes networks or ports (`compose.sh`) | run `tests/e2e_template.sh` |

Apps already added keep their old settings, so changing the first row breaks projects that
copy the change. Avoid it.

## Change it

1. Change files in `repository-template/`, on a branch.
2. `repository-template/scripts/check.sh` must exit 0.
3. If compose, nginx or a Dockerfile changed, run `tests/e2e_template.sh` too (the command is
   at its top). It deploys two apps side by side with real Docker.
4. Add a version to `repository-template/CHANGELOG.md`: patch for updates, minor for
   additions, major when a project must change by hand. Always fill in
   "For existing projects" with exact files and steps; an AI follows them.
5. Merge into `main` of server-manager.

Dependabot opens its pull requests for the template in **this** repo
(`.github/dependabot.yml`). It also does in the published copy: close those, and update here.

## Publish it

Only with the owner's yes, from an up-to-date `main`:

```sh
git subtree push --prefix=repository-template git@github.com:<owner>/web-app-template.git main
```

First time only: create the repo, publish, then mark it as a template.

```sh
gh repo create <owner>/web-app-template --private
gh repo edit <owner>/web-app-template --template
```

If the push is refused, someone committed to the copy. Bring that change into
`repository-template/` first; do not force the push before you have looked at it.
