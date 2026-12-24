# Clear menu text - design

## Intent
Menus show a short code on the left (`check`, `auto`, `tool`, `kill`, `sshdeny`,
`A_DISK`, `uid0` ...) next to a terse description. The owner finds these unclear
("what is check / auto / tool?") and wants every menu to say plainly what each item
does. UI language stays English. All menus get the same treatment.

## Decisions (user)
- English.
- All menus, one consistent style.
- Approach: hide the left code column on menus of fixed options and show one full
  line per item (chosen over renaming the codes).

## Goals / non-goals / anti-goals
- Goals: every fixed-option item reads as "<what it is> - <what it does>", fits an
  80x24 SSH terminal without being cut, and tells the admin what will happen (looks
  only / changes something / asks first). Each menu's header text says where to
  start when that is not obvious.
- Non-goals: Thai UI; changing what any item does; changing module names in the main
  menu; rewriting help screens beyond keeping their references correct.
- Anti-goals: an item that does nothing when chosen (tag / case mismatch), a menu
  whose rows lose their meaning because the hidden column carried it (data lists),
  descriptions cut with ".." on an 80-column terminal.

## Approaches
1. **Hide the tag column on fixed-option menus (chosen).** whiptail `--notags`,
   dialog `--no-tags`. Internal tags stay the same, so `case` branches are untouched;
   only description strings change. About 64 characters per line at 80 columns.
2. Rename the tags to readable words. Rejected: only ~45 characters for the
   description, and every tag must be changed in two places (menu + case) - a typo
   gives a silent dead item.

## Design

### UI layer (`lib/ui.sh`)
- `UI_NOTAGS=1` given as a prefix on the call (`UI_NOTAGS=1 ui_menu ...`,
  `UI_NOTAGS=1 ui_checklist ...`) hides the tag column. Without it, nothing changes.
- whiptail: add `--notags`; dialog: add `--no-tags`.
- The description width used by `_fit` grows by the tag width when tags are hidden.
- Plain mode: print ` N) <description>` (no tag column); the returned value is still
  the tag. Checklists: ` N) [x] <description>`.

### Which menus
- **Fixed-option menus** (every item is an action): use `UI_NOTAGS=1` and rewrite the
  descriptions. This includes every module's own menu and their sub-menus (e.g.
  Monitor, Services actions, Alerts, Alert limits, Network, Speed test, DNS servers,
  User Management, Edit user, Access control, Groups, Permissions, Root account,
  Security, Firewall, Block IP, fail2ban, SSH Manager, SSH port step 2, Log Viewer,
  Follow live, Disk Manager, File actions, RAM Manager, Memory limits, Swap,
  Swappiness, Swap size, Optimization, Server Settings, Timezone, Date & time,
  Locale, Power, Reboot, Updates, password method, sudo kind, ACL who / rights, root
  enable mode, delete-user home choice, chmod/chown prompts that are menus).
- **Checklists whose tags are codes**: Alerts "Choose alerts" (`A_DISK` ...), Free
  disk space (`pkgcache` ...): `UI_NOTAGS=1`, descriptions already carry the meaning
  (adjust wording where needed).
- **Lists whose tags are codes and whose rows are findings**: Security audit
  (`uid0` ...) and Optimization check (`swap` ...): `UI_NOTAGS=1`; the row text
  (level mark + title) already says everything.
- **Data pickers stay as they are** (tag = real data the admin must see): users,
  groups, shells, services, processes, sessions, ports, files, log files, IPs,
  timezones, SSH keys, chats, URLs, ACL entries, firewall rules, containers,
  locale names, the main menu (module names).
- **Mixed menus** (data rows plus one action like `add` / `manual` / `..` / `custom`):
  keep tags shown; make the action row's description explicit (e.g. "Add a website
  to watch", "Type the chat id myself"). Tags are not renamed.

### Writing rules for descriptions
- Form: `<Item name> - <what it does>`; the item name is 1-3 words, Title-case first
  word, and is the name used for that item everywhere else (see breadcrumbs).
- Say the effect: "(only shows)", "(asks first)", "restarts X", "cannot be undone"
  where true. Live state stays (ON / OFF / counts / versions).
- Max **62 characters** including live values, so the line fits 80 columns
  (W = 76, box border and padding ~12). Longer explanations go in the menu's header
  text or its Help screen.
- Header text: at most 3 lines; where useful, end with "Start with: <item>".
- English, plain words, same tone as the existing help screens.

### Breadcrumbs stay true
Help screens and messages point to items as `Menu > Item` (e.g. "Monitor > Open
ports", "Security > Block an IP address", "Access control > Kill"). After the
rewrite, every such reference must use the item name that is now shown. Either keep
the existing names as the item names, or update the references in the same change.

### Tests
- `tests/ui_test.sh` (run by `tests/run.sh` together with the existing suite, in the
  Debian image with whiptail added):
  - With a stub `whiptail` function recording its arguments: `UI_NOTAGS=1 ui_menu`
    passes `--notags`; without the prefix it does not; same for `ui_checklist`;
    dialog gets `--no-tags`.
  - Plain mode: `UI_NOTAGS=1` prints descriptions without tags and still returns the
    chosen tag.
  - With tags hidden at 80 columns, a 62-character description is not shortened.
- Static check (same test file): every `UI_NOTAGS=1 ui_menu` / `ui_checklist` item
  description that is a literal string is at most 62 characters (parse the source;
  strings with `$(...)` are measured with a placeholder of 8 characters per
  expansion).
- Manual look: run the tool in the container under `tmux` at 80x24 with real
  whiptail, open each module menu and its sub-menus, capture the panes, check nothing
  is cut and every item still opens what it did before.

## Left to the builder
- Exact wording of every description and header (within the rules above).
- Exact width arithmetic for `_fit` with hidden tags.
- Whether a borderline menu is "fixed" or "mixed" - follow the rule: if hiding the tag
  loses information the admin needs, it is mixed.

## Release
The work ends at commits on main. Publishing v1.0.2 (VERSION bump, tag, GitHub
Release) is a separate step the owner approves at the end. The test runner must run
every test file (not only selfupdate_test.sh), and the test image gets whiptail.
