# shellcheck shell=bash
# =============================================================================
#  80-optimize/help.sh - explanations for every check and the help page
#  (text kept within 68 columns so it fits an 80-column terminal)
# =============================================================================

opt_explain() {
    case $1 in
        disk) cat <<'EOF'
WHY IT MATTERS
  A full disk is the most common cause of a "suddenly broken" server:
  databases stop writing, logins fail, updates break half way.
  Keep at least 15% free.

FIX
  Disk Manager > Free disk space: caches, old logs, packages.
  To find what else is big: Disk Manager > Biggest folders / files.
EOF
        ;;
        inodes) cat <<'EOF'
WHY IT MATTERS
  Every file uses one inode. With millions of tiny files (cache,
  sessions, mail queue) the disk is "full" even with free space.

FIX
  Find the folder with many files (often a cache or session folder)
  with Disk Manager > Biggest folders, and clean it.
EOF
        ;;
        memory) cat <<'EOF'
WHY IT MATTERS
  When available memory runs out the server slows down, then the
  kernel kills programs to survive.

WHAT TO DO
  See who uses the memory (RAM Manager > Memory status). Restart
  a leaking service, limit it, add swap, or add RAM.
EOF
        ;;
        load) cat <<'EOF'
WHAT LOAD MEANS
  Load = how many programs want the CPU at the same time.
  Load below the number of cores = fine.
  Load above it = programs wait in a queue, the server feels slow.

WHAT TO DO
  Find the busy program (Live Status > Top processes). A stuck one can be
  stopped; a busy website may need more CPU or caching.
EOF
        ;;
        oom) cat <<'EOF'
WHY IT MATTERS
  "Out of memory" kills happen when RAM (and swap) is full. The kernel
  kills the biggest program - often your database or web server.

WHAT TO DO
  See what was killed, then: add swap (quick fix), reduce the
  program's memory settings, or add RAM.
EOF
        ;;
        failed) cat <<'EOF'
WHY IT MATTERS
  A failed service is a background program that crashed or could not
  start - often a web server, database or backup job.

WHAT TO DO
  Open it and read the logs: the last lines usually say why
  (bad config file, port already used, disk full). Fix, then restart.
EOF
        ;;
        reboot) cat <<'EOF'
WHY IT MATTERS
  Some updates (kernel, system libraries) only take effect after a
  reboot. Until then the server still runs the old, unpatched code.

RECOMMENDED
  Schedule the reboot at night (03:00) when nobody is using it.
EOF
        ;;
        kernel) cat <<'EOF'
WHAT IT MEANS
  This system runs inside a container (Docker / LXC). Memory, swap
  and kernel settings belong to the host machine, so they are not
  shown here. Tune them on the host.
EOF
        ;;
        swap) cat <<'EOF'
WHAT IS SWAP
  Disk space used as emergency memory. Without swap, the moment RAM
  is full the kernel kills a program (your database, web server ...).
  With swap the server gets slower for a while instead of crashing.

FIX
  Create /swapfile: 2 GB on small servers, 4 GB otherwise. It stays
  on after reboot. Undo: Changes made by this tool.
EOF
        ;;
        swappiness) cat <<'EOF'
WHAT IT IS
  vm.swappiness (0-100) = how eagerly Linux moves memory to swap.
  The default 60 is made for desktops; a server then swaps out parts
  of the database or web server while RAM is still free = slow.

FIX
  swappiness 10: swap only when RAM is really needed.
  vfs_cache_pressure 50: keep file/folder info cached longer.
EOF
        ;;
        bbr) cat <<'EOF'
WHAT IT IS
  Congestion control decides how fast TCP sends data. The default
  (cubic) slows down a lot when a packet is lost. BBR, made by
  Google, measures the real bandwidth instead: faster downloads and
  pages for users far away or on mobile networks.

FIX
  net.core.default_qdisc=fq + tcp_congestion_control=bbr.
  Applies to new connections immediately; safe to undo.
EOF
        ;;
        conn) cat <<'EOF'
WHAT IT IS
  somaxconn = how many new connections can wait while the program
  (nginx, apache, node ...) accepts them. Too small = connections
  are dropped under load spikes, users see timeouts.

FIX
  somaxconn 4096, tcp_max_syn_backlog 8192,
  netdev_max_backlog 16384. Programs pick it up when restarted.
EOF
        ;;
        panic) cat <<'EOF'
WHY IT MATTERS
  After a kernel crash ("panic") Linux by default waits forever. A
  remote server then stays dead until someone reboots it by hand.

FIX
  kernel.panic=10: reboot automatically 10 seconds after a crash,
  so services come back by themselves.
EOF
        ;;
        inotify) cat <<'EOF'
WHAT IT IS
  inotify lets programs watch files for changes (Node.js dev
  servers, VS Code remote, Docker, sync tools). Low limits cause
  "ENOSPC: System limit for number of file watchers reached".

OPTIONAL
  Only needed if you run such tools. Raises the limit to 524288
  (uses a little kernel memory only when actually used).
EOF
        ;;
        nofile) cat <<'EOF'
WHAT IT IS
  Every connection, file and socket is an "open file". Busy web
  servers and databases need thousands; with a low limit they fail
  with "Too many open files".

OPTIONAL
  Needed for busy web / database / proxy servers. Raises the soft
  limit to 65535 for services and users.
EOF
        ;;
        trim) cat <<'EOF'
WHAT IT IS
  TRIM tells an SSD which blocks are free. Without it the SSD has to
  erase blocks while writing and gets slower over time.

FIX
  Enable fstrim.timer: TRIM all filesystems once a week.
EOF
        ;;
        journal) cat <<'EOF'
WHY IT MATTERS
  System logs (journald) may grow to 10% of the disk (max 4 GB).
  On small disks that fills the disk; big logs also make
  journalctl slow.

FIX
  Limit the journal to 500 MB (older entries are removed first)
  and always keep 1 GB of disk free.
EOF
        ;;
        time) cat <<'EOF'
WHY IT MATTERS
  A clock that drifts breaks HTTPS certificates, makes logs from
  different servers impossible to compare, and runs cron jobs at
  the wrong time.

FIX
  Turn on automatic time sync (NTP) with systemd-timesyncd/chrony.
EOF
        ;;
        autoupd) cat <<'EOF'
WHY IT MATTERS
  Most hacked servers run software with holes that were fixed long
  ago. Installing security updates automatically closes them within
  a day.

FIX
  Debian/Ubuntu: unattended-upgrades (security updates only).
  RHEL/Fedora: dnf-automatic with upgrade_type = security.
  The server is never rebooted automatically.
EOF
        ;;
        updates) cat <<'EOF'
WHAT IT MEANS
  Newer versions of installed packages are available (bug fixes,
  security fixes, sometimes new features).

FIX
  Installs all updates now. Config files you changed are kept.
  Best done when a short service restart is acceptable.
EOF
        ;;
    esac
}

optimize_help() {
    ui_text "Help: Optimization" <<'EOF'
WHERE TO START
  1. Optimization check - fix the [!!] and [!] items.
  2. Live Status > Overview - look at it when the server feels slow.
  3. Every month: run the Optimization check again.

WHAT THIS MENU DOES
  Optimization check  scans the server and explains each problem;
                      every fix can be undone.
  Changes made        every setting this tool changed, with undo.

RELATED MENUS
  Live Status         CPU, RAM, disks, ports, services, top programs.
  Disk Manager        biggest folders / files, free disk space.
  RAM Manager         memory per app, memory limits, swap.
  Updates             package and security updates, reboot.

WHEN THE SERVER IS SLOW
  CPU load high?     Live Status > Top processes -> which program?
  Memory full?       RAM Manager > Memory status, add swap.
  Disk full?         Disk Manager > Free disk space.
  A site is down?    Live Status > Services > Failed services.

WHERE CHANGES ARE STORED
  Kernel settings  /etc/sysctl.d/90-server-manager-*.conf
  Swap             /swapfile + a line in /etc/fstab
  Log size         /etc/systemd/journald.conf.d/90-server-manager.conf
  Open files       /etc/security/limits.d/90-server-manager.conf
EOF
}
