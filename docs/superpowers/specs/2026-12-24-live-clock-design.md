# Live clock in the top bar - design

## Intent
The top bar (backtitle) shows the date and time, but the time is read once when a
screen opens, so it stops while the admin sits on a menu. The admin wants the time
on that bar to be the real current time (HH:MM, no seconds).

## Goals / non-goals / anti-goals
- Goal: in whiptail and dialog mode the time on the top bar follows the real clock
  to the minute, on every box (menu, msgbox, yesno, input, textbox).
- Non-goal: seconds; a clock in plain mode; a clock on full-terminal screens
  (apt output, htop, less, Overview dashboard, log follow, cleanup output).
- Anti-goal: anything that can break input, leave junk on full-terminal screens,
  or leave a clock process running after the tool exits.

## Approaches
1. **Background painter (chosen by the user).** A background process rewrites
   the time on row 1 when the minute changes. Works with whiptail and dialog, no
   flicker. Risk: a write that lands while whiptail draws can leave a glitch on
   the top bar until the next redraw.
2. Redraw menus every N seconds with `dialog --timeout`. Rejected: whiptail has no
   timeout, would force dialog (not installed on Ubuntu), flickers, breaks input boxes.
3. Drop the time or label it "opened at HH:MM". Rejected: no live clock.

## Design
- New functions in `lib/ui.sh`: `clock_start`, `clock_stop`.
- `clock_start` is called once after `core_init` in the interactive path only
  (never with `--alerts-run`, never when `UI=plain`, never when there is no
  /dev/tty). It starts one background loop and remembers its PID.
- The loop paints only while a box is on screen: `_box`, `ui_text` (whiptail /
  dialog branches) and `ui_info` set a flag file (in the tool's temp area) before
  starting whiptail/dialog and remove it after it returns. Every non-box screen
  (run_visible, htop, less, overview, follow, cleanup) therefore gets no clock
  without listing them one by one. ui_info returns at once, so its flag is
  cleared right away (no ticking under "please wait" boxes - acceptable).
- It writes only when the minute changes (the bar is already correct when a box
  opens), checking about every 2 s. One write: save cursor, move to row 1 at the
  column where the date/time segment of `backtitle` starts, print the segment in
  the bar's colours, restore cursor - as one printf to /dev/tty.
- It rewrites the whole date/time segment (`%a %d %b %Y  %H:%M %Z`), not only
  HH:MM, so the day also changes at midnight. Display precision stays HH:MM.
  (Builder's call, noted for the user.)
- The column comes from the length of the backtitle text before the date/time
  segment, plus the offset at which whiptail / dialog draws the backtitle. Skip
  the write if the terminal is too narrow for the whole segment.
- Shutdown: `clock_stop` kills the loop; it is called from the existing EXIT
  trap and before `exec` in `tool_update` (exec keeps the PID, so the loop would
  otherwise survive into the new instance). The loop also exits on its own when
  the main process is gone (`kill -0 $PPID`-style check).

## Left to the builder
- The exact colours of the top bar (newt default palette on Debian/Ubuntu, dialog
  default `screen_color`) and the exact draw offset of the backtitle in each
  program: check on a real server and match them.
- Flag file location and loop interval details.

## Testing
- Manual on a Linux server, whiptail and dialog: sit on a menu across a minute
  change; open an input box and type across a minute change (text and cursor
  must be intact); open apt / htop / Overview / log follow and confirm nothing is
  drawn there; exit (Esc, Ctrl+C) and confirm no clock process is left
  (`pgrep -f server-manager`); `--alerts-run` starts no loop.
