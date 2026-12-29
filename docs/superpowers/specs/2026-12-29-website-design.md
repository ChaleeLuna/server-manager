# Website: see everything about this server from a phone, through Tailscale

## Intent
The owner opens one private page, on a phone or a computer, and sees whether the server is
fine and, if not, what is wrong. It shows what the menus show, without SSH.

- **Goals:** answer "is it fine?" at a glance; every topic of the tool readable on a phone;
  modern pastel look in the style of iOS 27.
- **Non-goals:** changing anything from the page; public access; several servers; replacing
  Telegram alerts; long-term metrics (more than 30 days).
- **Failure even if it works:** a page that gives someone a way into the server, shows a
  secret, or slows the server down.

## Decisions
By the owner:
- Only their own Tailscale account, recognised by Tailscale; no password. More accounts
  may come later.
- Part of server-manager, not a container app. Port **9001**.
- Look **A, glass widgets**: pastel wallpaper, translucent widgets, ring gauges
  (mockup: `visual-style.html`, direction A).

Proposed, for the owner to correct:
- View only. No button on the page changes the server.
- Passwords, tokens and `.env` values are never shown.
- Page text is Thai; names of menus and technical terms stay as in the tool.
- Dark mode follows the phone. Log pages use a nearly solid background, so long text
  stays readable.

## Approaches
1. **Built in: Python from Ubuntu + a ready-made static page (chosen).** Nothing to build,
   works when Docker is down, same checks as the menus. Cost: we write the page ourselves.
2. React + FastAPI in a container, like the templates. Familiar, but stops with Docker and
   needs deep access to the host from a container.
3. Netdata or Cockpit. Ready today, but knows nothing about our apps, backups and alerts,
   and has its own look. Cockpit can also change the server.

## How it works
```
phone --Tailscale--> tailscale serve :9001 --> web process --> root reader
                     (HTTPS, adds who it is)   (no rights)     (fixed list, read only)
```
- **Web process** `server-manager-web.service`: Python standard library only, own system
  user `server-manager-web`, listens on `127.0.0.1` (first free port from 19001). Serves
  the page and JSON. Reads CPU, RAM, swap, load and network from `/proc` itself.
- **Root reader** `server-manager-web-read.socket`: a unix socket only that user can open
  (mode 600). Each connection starts `server-manager.sh --web-read`, which reads **one
  line**, answers with JSON and ends.
  - The line is a topic from a fixed list, or `log <id>` where `<id>` is in the list of
    logs the reader makes itself. Anything else is refused. Input is never used as a path,
    a pattern or part of a command before it matched that list.
  - It calls the functions the menus use. Pages that only print to the terminal get their
    data split out, so the menu and the website share one source.
  - systemd makes the file system read-only for it, except the tool's state folder and
    log. At most 4 at once, 20 seconds each.
- **Load:** live numbers every 2 seconds, only while the page is visible. Other topics are
  reused for 10 to 60 seconds, slow ones (security, updates, Google Drive) for 10 minutes,
  and one topic is never read twice at the same time. With nobody looking, only the
  history sample runs.
- **History:** the web process samples every 10 seconds and keeps one average a minute for
  24 hours and one per 15 minutes for 30 days, in `/var/lib/server-manager-web`. Disk
  growth uses the daily samples Alerts already keeps.

## Who gets in
Every request must pass all of these, or gets 403 with no detail:
1. The connection comes from a process of **root** on this server, looked up in
   `/proc/net/tcp`. `tailscale serve` runs as root; a GitHub runner or an app does not. So a
   local program cannot send a made-up name. (Tailscale's own advice is only to listen on
   localhost, which does not stop local programs. A unix socket target would, but
   Tailscale does not document one.)
2. `Tailscale-User-Login` is the owner. Tailscale removes copies sent by a visitor.
3. `Host` is this server's tailnet name with port 9001.

Only `GET` and `HEAD` exist. Funnel visitors and tagged devices have no name, so are refused.

**Left over:** a process that is already root on the host, including a root container on the
host's network, can pass check 1. It could already read all this.

**Text from strangers:** logs hold text attackers choose (user names, web addresses). It is
only ever placed as plain text, and the page may load nothing from other sites
(`Content-Security-Policy`). No outside fonts, scripts or images.

**Secrets:** logs pass a filter that hides every app's `.env` values, stored database
passwords, the Telegram token, and passwords inside addresses (`://user:***@`). The process
list shows program names without arguments. A secret the tool does not know, printed by a
program into its own log, cannot be recognised; the help page says so.

## Pages
Phone: tab bar with 5 places. Computer: the same as a sidebar, widgets in more columns.

| Tab | Shows |
|---|---|
| **Dashboard** | overall state and its reasons; rings for CPU, RAM, disk, swap; 24 h chart; apps; last backup; alerts; updates |
| **Live Status** | CPU, load, RAM, swap, network, each disk with forecast; charts for 1 h, 24 h, 30 days; top processes; services; open ports and firewall; who is logged in |
| **Apps** | deployed apps: state, address, version, deploy history; Docker containers with CPU, RAM, ports; Docker disk use; databases with size and connections |
| **Security** | security check list; firewall; fail2ban; SSH logins and failed attempts |
| **More** | Logs, Alerts, Backups, Updates, Server Settings |

- **Logs:** errors, system, kernel, boot, logins, firewall, web server, updates, this tool,
  each service, each container, each app's last deploy. Last 300 lines, a filter box that
  searches those lines, newest first, refresh button.
- **Alerts:** on or off, last check, active problems with start time, which rules and
  limits are set, last restore test.
- **Backups:** database and server backups on the server and on Google Drive, with date and
  size; schedule; last result.
- **Updates:** waiting packages, security ones marked; automatic updates; reboot needed;
  server-manager version.
- **Server Settings:** name, system, kernel, uptime, time zone, addresses, DNS, scheduled
  tasks, accounts with admin rights.

**Overall state**, always an icon and words with the colour:
- **Problem:** a failed service, an app or container that is down or unhealthy (not one the
  owner stopped), disk or RAM past the Alerts limit, a CRIT in the security check.
- **Look at this:** reboot needed, security updates waiting, last backup failed or a day
  late, disk full within the forecast limit.
- **Fine:** none of these. WARN items of the security check stay on the Security page, so
  the state is not yellow forever.
- **Unknown:** data too old or not readable. Never shown as fine.

**When something is missing:** each widget fails alone and says why ("Docker is not
running", "No backup yet, turn it on in Database > Backup"). When the connection drops, the
last numbers stay, greyed, with their time.

**Readable:** text contrast at least 4.5:1 on the glass, touch targets at least 44 px,
keyboard use, reduced motion and reduced transparency respected, charts also as a table.
Can be added to the phone's home screen.

## In the tool
New main menu item **Website**:
- **Turn on:** checks systemd, Tailscale, Python and `jq` (offers to install what is
  missing), and that port 9001 is free on Tailscale. Shows the account that will get in and
  asks. Then starts it, tests it, and shows the address and a QR code when `qrencode` is
  installed. If a step fails, what was made is removed and the reason shown.
- **Status**, **Restart**, **Allowed account**, **Turn off** (asks whether to delete the
  history), **Help**.

Around it:
- Settings in `/etc/server-manager/web.conf`, so Server Backup already includes them;
  after a restore the to-do list says to turn the website on again.
- Self-update and going back restart the website when it is on.
- Deploy never gives its ports to an app.
- Alerts already reports a failed service, so also this one.

## Checks
- Bash tests: every topic gives valid JSON on a full, an empty and a Docker-less server;
  unknown topics, paths and shell characters are refused; secrets planted in logs do not
  come out; turn on, a failure half way, turn off, update and restore.
- Python tests: each entry rule alone (wrong name, no name, wrong Host, connection not from
  root); no method but GET and HEAD; history averages and trimming; reuse of answers.
- Real browser, phone and computer size, light and dark: every page, long logs, hostile text
  in a log, each overall state, lost connection.
- `tailscale serve` is a stand-in in the tests. The real one is checked on the owner's
  server, including that a request made on the server by a normal user is refused.

## Left to the builder
File split inside `lib/modules/87-website/`, JSON field names, exact reuse times, chart
drawing (own SVG, no library), exact pastel values within the contrast rule.

## Order of work
1. Reader: topics and logs as JSON, with the secret filter.
2. Web process: entry rules, reuse, history.
3. Menu, systemd units, Tailscale, update and restore.
4. Page: Dashboard and Live Status, then Apps, Security, More.
5. Browser check, README and help, then try on the real server.

## Added after v1.9.0: user name and password
- On top of the Tailscale account, not instead of it. Required: without one set, the page shows nothing but where to set it.
- Set in **Website > User name and password**. `web.conf` keeps the name and a salted scrypt hash. A change logs out every device.
- Sessions have no end date. One file per device in `/var/lib/server-manager-web/sessions`, named after the hash of its token; the time of the file is when it was last used. **Website > Logged in devices** deletes the file, which logs the device out at its next question (2 seconds on an open page).
- The cookie is `__Host-`, Secure, HttpOnly, SameSite=Strict. Browsers keep a cookie 400 days at most, so every visit starts that again.
- POST only to `/api/login` and `/api/logout`, only from the page's own address (apps on this server share its name, with another port).
- 5 wrong tries, then a wait of 30 seconds that doubles up to 15 minutes.
- Going back to a version without this turns the website off, as it would open without a password.
