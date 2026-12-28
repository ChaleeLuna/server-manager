# Repository template Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A React + FastAPI template repo that server-manager deploys with no file edited, with AI instructions and a security update routine.

**Architecture:** `repository-template/` is the source of a separate GitHub template repo. nginx in the frontend container is the app's only entry and proxies `/api/` to the backend. "From template" in Add app fills in the matching settings; the deploy engine is unchanged.

**Tech Stack:** bash, Docker Compose, React + Vite + TypeScript, FastAPI + SQLAlchemy + Alembic + uv, GitHub Actions, Dependabot.

**Spec:** docs/superpowers/specs/2026-12-28-repository-template-design.md

## Global Constraints
- Service `frontend`, port `8080`, health path `/api/health`, branch `main`, file `docker-compose.prod.yml`.
- nginx reaches the backend only as `api.internal`, an alias on the app's `default` network.
- No `ports:`, `container_name`, `name:` or relative data mounts in the production compose file.
- Pull request code never runs on a self-hosted runner. Only `actions/*`, pinned to a commit.
- Tool folder default `/opt/server-manager`, repo variable `SERVER_MANAGER_DIR`.
- Everything a check needs runs in Docker; no Node or Python on the host.

## Review Focus
- Two apps with a database, one backend down: its site must fail, not show the other app's data (Task 4).
- Backend recreated with a new address: nginx finds it again (Task 4).
- Database down: `/api/health` answers 503, not 200 or a hang (Task 3).
- Repo name with capitals, dots, or already in use: refused with the reason, nothing saved (Task 2).
- Updating from a version that already has the new folders: self-update still accepts its own folder (Task 1).

---

### Task 1: Self-update knows the new entries
**Files:** Modify `lib/modules/90-update/selfupdate.sh`; test `tests/selfupdate_test.sh`
**Interfaces:** Consumes and produces `selfupdate_foreign_entry` (unchanged signature).
- [ ] Test: with `repository-template/` and `.github/` beside `server-manager.sh`, `selfupdate_foreign_entry` exits 1; with `other/` it prints `other`. Run: FAIL.
- [ ] Add both names to the known list. Run: PASS. Commit.

### Task 2: Add app > From template
**Files:** Modify `lib/modules/47-deploy/{config,apps,menu,help}.sh`; test `tests/deploy_test.sh`
**Interfaces:** Produces `dp_add_from_template`, `dp_add_menu` (template | other), `_dp_add_finish` (mode, local port, database, save, runner: shared by both flows), `DP_TEMPLATE_DIR=/opt/server-manager`.
- [ ] Tests: answers `me/shop`, `none`, `no`, `REGTOKEN` save name `shop`, `frontend`, `8080`, `/api/health`, `main`, `docker-compose.prod.yml`, and show no workflow; `me/My.Shop` then cancel saves nothing and says why; an existing name is refused; the `SERVER_MANAGER_DIR` hint shows only when the tool is elsewhere; the menu sends `template` and `other` to the right function. Run: FAIL.
- [ ] Implement; `dp_add_app` keeps its questions and order. Help: section STARTING FROM THE TEMPLATE. Run: PASS, all older tests too. Commit.

### Task 3: The template
**Files:** Create `repository-template/` as listed in the spec, except the documents.
**Interfaces:** Produces `scripts/check.sh` (exit 0 = all good), `/api/live`, `/api/health`.
- [ ] Tests first: backend `/api/live` 200; `/api/health` 200 with `database: "off"`, 200 `"ok"`, 503 `"down"`; frontend shows the API state, and an error when the API fails. Run: FAIL.
- [ ] Implement the app, Dockerfiles (stages `test`, `dev`, final runtime), nginx, both compose files, `start.sh` (migrate only with `DATABASE_URL`, then uvicorn).
- [ ] `scripts/check.sh`: production compose rules, tests, type check, builds, `npm audit`, `pip-audit`, then the production stack with a throwaway PostgreSQL answers `/`, `/some/page` and `/api/health`. Run: exit 0. Commit with the workflows and `dependabot.yml`.

### Task 4: Real deploy of two apps
**Files:** Create `tests/e2e_template.sh` (pattern of `tests/e2e_deploy.sh`, own network and container names)
- [ ] Deploy `shop-a` and `shop-b` from the template through `dp_deploy`, each with its database on one shared network. Assert: both healthy; with a's backend stopped, a's `/api/health` never answers 200 in 10 tries and b's does; a's backend recreated is reachable again. Run: 0 failures. Commit.

### Task 5: Documents and upkeep
**Files:** Create `repository-template/{README,AGENTS,CLAUDE,CHANGELOG}.md`, `docs/repository-template.md`, `.github/dependabot.yml`, `.github/workflows/template.yml`
- [ ] Write them as the spec says. Check: every path and command named in AGENTS.md exists; YAML parses; full test suite and `check.sh` pass. Commit.
