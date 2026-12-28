# Maintaining the repository templates

For an AI or a person changing a template. The folders here are the **only source**. The
GitHub repos are published copies, marked as template repos; new projects are made from
them. Do not commit or merge there: publishing would fail.

| Folder | Published as | Backend |
|---|---|---|
| `repository-template/` | `web-app-template` | Python FastAPI |
| `repository-template-node/` | `web-app-template-node` | Node.js Fastify |

What does not depend on the backend (`frontend/`, `scripts/`, workflows, `AGENTS.md` ...) is
the same in both: change both. `tests/template_test.sh` has the list and compares them.
`DP_TEMPLATES` in `lib/modules/47-deploy/config.sh` is the list Create app offers.

Read `repository-template/AGENTS.md` first: its rules hold for the template too, and it has
the security update routine.

## What depends on what

| If you change | also change |
|---|---|
| service name, port, health path, compose file, branch | `dp_add_from_template` (`apps.sh`) and `_dp_create_app` (`create.sh`) in `lib/modules/47-deploy/`, their tests, and rule 1 in `AGENTS.md` |
| the tool's default folder in `deploy.yml` | `DP_TEMPLATE_DIR` in `lib/modules/47-deploy/config.sh` |
| how Deploy writes networks or ports (`compose.sh`) | run `tests/e2e_template.sh` |

Apps already added keep their old settings, so changing the first row breaks projects that
copy the change. Avoid it.

## Change it

1. Change the files on a branch, in both folders when they are shared.
2. `scripts/check.sh` of each changed template and `tests/run.sh` must exit 0.
3. If compose, nginx or a Dockerfile changed, run `tests/e2e_template.sh` too (the command is
   at its top; `-e TEMPLATE=repository-template-node` for the other). It deploys two apps side
   by side with real Docker.
4. Add a version to the template's `CHANGELOG.md`: patch for updates, minor for
   additions, major when a project must change by hand. Always fill in
   "For existing projects" with exact files and steps; an AI follows them.
5. Merge into `main` of server-manager.

Dependabot opens its pull requests for the template in **this** repo
(`.github/dependabot.yml`). It also does in the published copy: close those, and update here.

## Publish it

Only with the owner's yes, from an up-to-date `main`:

```sh
git subtree push --prefix=repository-template https://github.com/<owner>/web-app-template.git main
git subtree push --prefix=repository-template-node https://github.com/<owner>/web-app-template-node.git main
```

First time only, for a new template: create the repo, publish, then mark it as a template.

```sh
gh repo create <owner>/<name> --private
gh repo edit <owner>/<name> --template
```

If the push is refused, someone committed to the copy. Bring that change into
the folder here first; do not force the push before you have looked at it.
