# Self-update from GitHub Releases - design

## Intent
Servers get server-manager by copying the folder onto them (no git). The owner
wants them to update from the menu: Check for Update shows when a newer release
exists, and one confirmation replaces the code with that release. Only versions the
owner chose to release reach the servers - not every push to main.

## Decisions (user)
- Releases are made by hand when ready, from branch `main` (`gh release create
  vX.Y.Z --target main`). Claude creates `v1.0.0` once this feature is done, after
  asking the user.
- Versioning restarts at **1.0.0** (semver). `VERSION="1.0.0"` in `lib/core.sh`, tag
  `v1.0.0`. The tag of a release always equals `v$VERSION` of its code.
- No server is a git clone. Updating = download the release and replace the folder.

## Goals / non-goals / anti-goals
- Goals: see the installed and the latest version; read the release notes; update
  with one confirmation; settings and state are kept; a broken download never
  replaces working code.
- Non-goals: git-based updating; drafts / pre-releases; automatic updates;
  Telegram alert for new versions.
- Anti-goal: a half-replaced folder, or an update that leaves the tool unable to
  start with no way back.

## Approaches
1. Two paths: git checkout of the tag for git clones, tarball otherwise. Not
   needed - there are no git clones.
2. **Tarball for every install (chosen).** One path to build and test.
3. Git only. Rejected: copied installs could not update.

## Design
**Where:** `lib/modules/90-update/update.sh`, replacing the git-based `tool_update`.
Menu item `tool` in Check for Update:
`Update server-manager (v1.0.0)` or `Update server-manager - v1.1.0 available`.

**Finding the latest release:** `GET https://api.github.com/repos/ChaleeLuna/server-manager/releases/latest`
with curl (public repo, no token; drafts and pre-releases are excluded by this
endpoint). Read `tag_name`, `tarball_url`, `body`, `published_at` without jq
(grep/sed, as telegram.sh does). The result for the menu label is cached for 1 hour
(`cached`); opening the item itself always asks GitHub again. Version compare with
`sort -V` on the numbers without the leading `v`.

**Flow when the item is chosen:**
1. No internet / API error -> say so, nothing changes.
2. Latest <= installed -> "v1.0.0 is the newest version."
3. Otherwise show installed version, new version, date and release notes (first
   ~30 lines); ask to install.
4. Download the tarball to a new temp folder next to the install folder (same
   filesystem): `$(dirname BASE_DIR)/.server-manager-new`. Extract (GitHub's tarball
   has one top folder `ChaleeLuna-server-manager-<sha>/`; strip it).
5. Check before touching anything: `server-manager.sh` and `lib/core.sh` exist;
   every `*.sh` passes `bash -n`; `VERSION` in the new `lib/core.sh` equals the tag.
   Any failure -> delete the temp folder, show why, nothing changed.
6. Give the new files the owner of the current folder; keep `server-manager.sh`
   executable.
7. Swap: remove the old `BASE_DIR.prev` if any, `mv BASE_DIR BASE_DIR.prev`,
   `mv new BASE_DIR`. If the second mv fails, move `.prev` back.
8. Log `tool updated vA -> vB`, stop background helpers (e.g. the live clock, if
   it exists by then), `exec` the new `server-manager.sh`.

**Going back:** if `BASE_DIR.prev` exists, the menu offers
`Go back to the previous version (v1.0.0)`, which swaps the two folders the same way.
Only one previous version is kept.

**Kept across updates:** everything outside the install folder:
`/etc/server-manager`, `/var/lib/server-manager`, the log, sshd/sudo/sysctl files,
the alerts timer (it points at `BASE_DIR/server-manager.sh`, whose path does not
change). Files someone added inside the install folder by hand are not carried
over; they remain in `.prev` until the next update.

**Developer copy guard (Claude's call):** if `BASE_DIR` contains `.git`, refuse:
"This is a development copy (git). Update it with git." So the updater never
overwrites the owner's working repo.

**Other changes:** `VERSION="1.0.0"`; the old "versions before 3.0" comment becomes
"older versions"; Check for Update help text: how updating works, where the previous
version is kept, how to go back.

**Requirements:** curl, tar, a writable parent folder of `BASE_DIR`. Missing curl
-> say how to install it.

## Releasing (owner's routine)
1. Set `VERSION` in `lib/core.sh` to the new number, commit, push to main.
2. `gh release create vX.Y.Z --target main --title vX.Y.Z --notes "..."`.

## Left to the builder
- Exact JSON parsing, temp naming, wording of the screens.

## Testing
- On Linux: a fake "latest release" served from a local file / env override for the
  API URL and tarball URL, to test: newer, same, older, API down, corrupt tarball,
  wrong VERSION in tarball, swap failure rollback, go back to previous.
- Real end-to-end once v1.0.0 and a test v1.0.1 exist (or against v1.0.0 with the
  install set to an older VERSION).
