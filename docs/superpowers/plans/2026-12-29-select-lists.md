# Lists instead of typing - plan

**Spec:** `docs/superpowers/specs/2026-12-29-select-lists-design.md`. Bash only, tests in Docker.

- [x] 1. `lib/shared/pick.sh`: `choose <title> <text> <current> <text when typed> [value desc]...`,
      `choose_num`, `choose_time`; `UI_DEFAULT` in `ui_menu` puts the cursor on the current value.
- [x] 2. `47-deploy/github.sh`: `dp_gh_repos`, `dp_gh_branches`, `dp_gh_compose_files`, `dp_gh_file`.
- [x] 3. `47-deploy/pick.sh` + `apps.sh`: Add app, From template, Edit app, hostname.
- [x] 4. Database, Server backup, Alerts.
- [x] 5. Security, Users, RAM, Docker, Disk, Language, Website.
- [x] 6. All tests, a try of the real menus, a self review.

## Review focus
- A list that cannot be loaded must never block the form.
- Cancel in the text box goes back to the list; cancel in the list leaves the form, nothing saved.
- Answers from GitHub or a compose file are checked like typed ones before they are saved.
- The token is in no file, log or command line.
