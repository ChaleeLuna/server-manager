# shellcheck shell=bash
# =============================================================================
#  users/help.sh - explanations shown from the Help items
# =============================================================================

help_menu() {
    local c
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "Help" "Pick a topic:" \
            users  "Users - UID, home, shell, status flags" \
            groups "Groups - primary vs extra, dangerous groups" \
            access "Access control - lock vs ban vs block SSH" \
            perms  "Permissions - sudo, owner, rwx, ACL" \
            root   "Root account - why and how to disable it") || return
        case $c in
            users)  help_users ;;
            groups) help_groups ;;
            access) help_access ;;
            perms)  help_perms ;;
            root)   help_root ;;
        esac
    done
}

help_users() {
    ui_text "Help: Users" <<'EOF'
WHAT IS A USER?
  A user (account) is a login identity. Give every person and every
  service its own account - never share one account between people.

PARTS OF A USER
  Login name     Name used to log in, e.g. somchai. Lowercase, no
                 spaces.
  UID            User ID number.  0 = root (super admin)
                 1-999 = system/service accounts (hidden by default)
                 1000+ = normal people
  Full name      Free text note - who the account belongs to.
  Home folder    Personal folder, usually /home/<name>. Settings,
                 SSH keys (~/.ssh/authorized_keys) and personal
                 files live here.
  Login shell    Program that starts at login.
                   /bin/bash          normal terminal
                   /usr/sbin/nologin  cannot log in (good for
                                      services/bans)
  Primary group  Group that owns the new files the user creates.
                 Usually a personal group with the same name as the
                 user.
  Extra groups   More groups that add rights (sudo, docker, www-data
                 ...).
  Password age   How many days a password stays valid before it must
                 change.
  Expiry date    After this date the account cannot log in at all.

STATUS FLAGS (in the user list)
  active    normal account
  SUDO      admin - can run commands as root
  LOCKED    password login is off. SSH keys STILL work!
  EXPIRED   past the expiry date - no login at all
  BANNED    banned with this tool (locked + expired + nologin)
  NO-SSH    blocked from SSH (DenyUsers)

NEW USERS
  Add user creates a random password, shows it ONCE in the summary
  and forces the owner to choose their own password at the first
  login. The password is never saved anywhere - copy it from the
  summary. Lost it? Edit user > Reset password makes a new one.

DEPLOY ONLY USERS
  Add user > Deploy only makes an account for a developer or a CI
  system that deploys apps and does nothing else:
    ssh deploy@<server> <app>
  It logs in with an SSH key only. There is no terminal, file copy
  or port forwarding, and sudo allows only the deploy of the apps you
  tick. It deploys the code that was pushed last. A push to GitHub
  still deploys without any account.
  An account that exists: Edit user > Make deploy only. It shows what
  the account loses first.
  After restoring a server: Edit user > Deploy apps sets it up again.
  Never add such an account to the docker group: that is root.

SSH KEYS
  A key pair = private key (stays on the owner's computer) + public
  key (the .pub line you paste here). Logging in with a key is much
  safer than a password and is required if you turn off SSH
  passwords. User Management > SSH keys (or SSH Manager) to add,
  list or remove keys.

TIPS
  - Changes to groups apply the next time the user logs in.
  - Deleting a user can keep, back up or remove the home folder.
EOF
}

help_groups() {
    ui_text "Help: Groups" <<'EOF'
WHAT IS A GROUP?
  A group is a set of users. Files and system features can give
  rights to a group, so putting a user in a group gives them those
  rights. Example: put developers in group "webteam" and give that
  group write access to /var/www - no need to set rights person by
  person.

PRIMARY GROUP vs EXTRA GROUPS
  Primary group  Every user has exactly one. New files the user
                 creates belong to it. Normally a personal group
                 named like the user.
  Extra groups   A user can be in many. Each adds the rights of that
                 group. (also called "supplementary groups")

GROUP ID (GID)
  0       root
  1-999   system groups made by the OS and installed software
  1000+   groups made by admins and personal groups of users

IMPORTANT GROUPS
  sudo / wheel / admin   ADMIN: run any command as root
  adm                    read logs in /var/log
  systemd-journal        read all logs with journalctl
  www-data / nginx       web server - owns website files
  users                  generic group for normal people

DANGEROUS GROUPS (= root-equivalent)
  docker, lxd, disk - a member can take full control of the server
  even without sudo. Only add people you would also give sudo.

SEE ALSO
  Groups > Group guide - every group on this server with an
  explanation.
EOF
}

help_access() {
    ui_text "Help: Access control" <<'EOF'
WHICH ONE SHOULD I USE?

  Lock password      Stops logging in WITH A PASSWORD (console, su,
                     SSH password). The user can still log in with
                     an SSH key. Use for: "make them use SSH keys
                     only" or a short pause.

  Block SSH          Puts the user in sshd "DenyUsers". No SSH at
                     all (password or key). Local console login
                     still works. Use for: users who must not reach
                     the server remotely.

  Account expiry     After a date the account is disabled
                     completely. Use for: interns, contractors,
                     temporary access.

  BAN                Lock + expire now + shell set to nologin + kick
                     out. Nothing works any more (password, key,
                     cron, su). Files are kept. Unban restores the
                     old state. Use for: suspected compromise, staff
                     who left.

  Kill sessions      Stops every running program of the user (logs
                     them out right now). Does not stop them logging
                     in again.

  Delete user        Removes the account. Use when you are sure it
                     is not needed - otherwise BAN first and delete
                     later.

IN SHORT
  Temporary stop .......... Ban  (undo: Unban)
  Stop remote access ...... Block SSH
  Auto-stop on a date ..... Edit user > Expiry date
  Gone forever ............ Delete user (with backup)
EOF
}

help_perms() {
    ui_text "Help: Permissions" <<'EOF'
SUDO (admin rights)
  sudo lets a user run a command as root, e.g.:
    sudo systemctl restart nginx
  Full sudo           any command, asks the user's own password
  NOPASSWD            any command, no password (for automation;
                      risky)
  Specific commands   only the listed commands, e.g. restarting a
                      service
  Rules are stored in /etc/sudoers.d/server-manager-<user> and
  checked with visudo before saving, so a typo cannot break sudo.

OWNER AND GROUP (chown)
  Every file has one owner user and one owner group.
  Example: chown alice:www-data  -> alice owns it, the web server
                                 group
  gets the group rights.

MODE (chmod)  -rwxr-x---
  The 9 letters are 3 sets: OWNER | GROUP | OTHERS (everyone else)
    r = read (4)    w = write (2)    x = run file / open folder (1)
  Add the numbers per set:
    7 = rwx   6 = rw-   5 = r-x   4 = r--   0 = ---
  Common modes:
    755  folders and programs everyone may use
    750  folder for owner + group only
    644  normal files (others can read)
    640  config files for owner + group
    600  private files, SSH keys, passwords

ACL (access control list)
  chmod only knows ONE group. An ACL adds extra users or groups with
  their own rights on a folder, without changing owner or mode.
  Example: give user "bob" read+write on /srv/project.
  Lines like  user:bob:rwx  in "Show permissions" are ACL entries.
EOF
}

help_root() {
    ui_text "Help: Root account" <<'EOF'
WHAT IS ROOT?
  root (UID 0) is the super administrator. It can do anything,
  including deleting the whole system. It exists on every Linux
  server, so attackers always try to guess its password first.

WHY DISABLE IT?
  - Attackers already know the user name "root".
  - With sudo, every admin action is logged under a real person's
    name.
  - Admins still get full power with:  sudo -i   or   sudo <command>

THE TWO SWITCHES
  Root password   locked = nobody can log in as root with a password
                  and "su" stops working. Root itself still exists
                  and services running as root keep working.
  Root SSH        PermitRootLogin  no                -> blocked
                                   prohibit-password -> SSH key only
                                   yes               -> password
                                   allowed
                  Change only root SSH: SSH Manager > Root login.

SAFETY
  This tool refuses to disable root unless another non-banned user
  with sudo exists. Test that you can log in as that user and run
  "sudo -i" in a second terminal BEFORE closing your current
  session.

UNDO
  Root account > ENABLE root again. If root never had a password
  (default on Ubuntu) you will be asked to set one.

NOTE (Ubuntu)
  On Ubuntu the root password is locked by default. That is normal.
EOF
}

help_safe() {
    ui_text "Help: Recommended setup" <<'EOF'
A SAFE SERVER IN 6 STEPS (do them in this order)

  1. Your own admin account
     User Management > Add user > Yes, full sudo.
     Log in with it instead of root.

  2. An SSH key for that account
     User Management > SSH keys > Add a key. Then test a new login:
       ssh <you>@<server>

  3. Disable root
     User Management > Root account > DISABLE root.
     From then on you use:  sudo -i

  4. SSH keys only
     SSH Manager > Password login (answer Yes to turn it OFF).
     Keep your session open and test a new login before closing it.

  5. fail2ban
     Security > fail2ban (it offers to install it). Also turn on
     Security > Firewall.

  6. Every month: Security > Security audit, Updates
     Ban accounts nobody uses, review sudo / docker members.

GOOD HABITS
  - One account per person, never shared.
  - Give sudo only to people who manage the server.
  - docker / lxd / disk groups = root. Treat them like sudo.
  - Someone leaves: Ban first (keeps files), delete later.
  - Check the audit log: Log Viewer > Changes made with this tool.
EOF
}
