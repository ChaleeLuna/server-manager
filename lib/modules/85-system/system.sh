# shellcheck shell=bash
# =============================================================================
#  85-system/system.sh - hostname, timezone, time sync, locale, scheduled tasks, power
# =============================================================================

current_tz() {
    timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || readlink /etc/localtime | sed 's|.*zoneinfo/||'
}
time_synced() { [[ $(timedatectl show -p NTPSynchronized --value 2>/dev/null) == yes ]]; }

# ---- hostname ---------------------------------------------------------------------
# hostname_set <name>  - renames the server (hostnamectl, /etc/hosts, cloud-init); 1 on failure
hostname_set() {
    local new=$1 old r=${SB_ROOT:-}
    old=$(hostname)
    if command -v hostnamectl >/dev/null && hostnamectl set-hostname "$new" 2>/dev/null; then :
    else echo "${new%%.*}" >"$r/etc/hostname"; hostname "${new%%.*}" || return 1
    fi
    # keep sudo / mail from complaining "unable to resolve host"
    local entry="$new"; [[ $new == *.* ]] && entry="$new ${new%%.*}"
    if grep -q '^127\.0\.1\.1' "$r/etc/hosts" 2>/dev/null; then
        sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t$entry/" "$r/etc/hosts"
    else
        printf '127.0.1.1\t%s\n' "$entry" >>"$r/etc/hosts"
    fi
    # cloud servers: stop cloud-init from putting the old name back at reboot
    if [[ -d $r/etc/cloud/cloud.cfg.d ]]; then
        echo "preserve_hostname: true   # set by server-manager" >"$r/etc/cloud/cloud.cfg.d/99-server-manager-hostname.cfg"
    fi
    log "hostname $old -> $new"
}

hostname_change() {
    local old new
    old=$(hostname)
    new=$(ui_input "Hostname" "The server's name (shown in the prompt, logs and mails).
Now: $old
Use lowercase letters, digits and '-', e.g. web-01 or db.example.com" "$old") || return
    new=${new,,}
    [[ $new == "$old" ]] && return
    [[ $new =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$ && ${#new} -le 253 ]] \
        || { ui_msg "Hostname" "Invalid name: '$new'."; return; }
    ui_yesno "Hostname" "Rename the server from '$old' to '$new'?
Open sessions keep the old name in the prompt until you log in again." || return
    hostname_set "$new" || { ui_msg "Hostname" "Could not change the hostname."; return; }
    ui_msg "Hostname" "The server is now called '$(hostname)'."
}

# ---- timezone ---------------------------------------------------------------------
_tz_list() {
    timedatectl list-timezones 2>/dev/null \
        || (cd /usr/share/zoneinfo 2>/dev/null && find . -type f -path './[A-Z]*' | sed 's|^\./||' | grep -v '^posix\|^right' | sort)
}

timezone_menu() {
    local c region items=() z tz
    c=$(UI_NOTAGS=1 ui_menu "Timezone" "Now: $(current_tz)   Server time: $(date '+%H:%M')   UTC: $(date -u '+%H:%M')
Affects log times, cron jobs and scheduled reboots. Many admins keep
servers on UTC; pick your own zone if you read logs in local time." \
        Asia/Bangkok "Thailand - Asia/Bangkok (UTC+7)" \
        UTC          "UTC - world standard time" \
        pick         "Other - choose from the full list") || return
    if [[ $c == pick ]]; then
        for z in $(_tz_list | grep / | cut -d/ -f1 | sort -u); do items+=("$z" ""); done
        region=$(ui_menu "Timezone" "Region:" "${items[@]}") || return
        items=()
        while read -r z; do items+=("$z" ""); done < <(_tz_list | grep "^$region/")
        tz=$(ui_menu "Timezone" "City in $region:" "${items[@]}") || return
    else
        tz=$c
    fi
    [[ -f /usr/share/zoneinfo/$tz ]] || { ui_msg "Timezone" "Unknown timezone: $tz (is the tzdata package installed?)"; return; }
    if ! timedatectl set-timezone "$tz" 2>/dev/null; then
        ln -sf "/usr/share/zoneinfo/$tz" /etc/localtime && echo "$tz" >/etc/timezone
    fi
    # cron reads the timezone only at start
    systemctl try-restart cron crond 2>/dev/null
    log "timezone -> $tz"
    ui_msg "Timezone" "Timezone is now $(current_tz). Server time: $(date '+%a %d %b %H:%M %Z')
Already-running programs may keep the old time until they restart."
}

# ---- clock sync ---------------------------------------------------------------------
time_menu() {
    local c
    c=$(UI_NOTAGS=1 ui_menu "Date & time" "$(timedatectl 2>/dev/null | grep -E 'Local time|Universal time|synchronized|NTP service' | sed 's/^ *//')
A wrong clock breaks HTTPS, logins with 2FA and log timelines." \
        status "Status - full time and sync status (only shows)" \
        on     "Sync ON - set the clock from the internet (recommended)" \
        off    "Sync OFF - stop automatic clock sync" \
        set    "Set by hand - type the date and time (only when sync is off)") || return
    case $c in
        status) { timedatectl 2>&1; echo; timedatectl timesync-status 2>/dev/null || chronyc tracking 2>/dev/null; } | ui_text "Time status" ;;
        on)     opt_fix_time ;;
        off)    ui_yesno "Time sync" "Turn OFF automatic time sync? The clock will slowly drift." \
                    && run timedatectl set-ntp false && opt_unmark time && ui_msg "Time sync" "Automatic time sync is off." ;;
        set)    time_synced && { ui_msg "Set time" "Time sync is on - the clock is already correct. Turn sync off first."; return; }
                local t; t=$(ui_input "Set time" "New date and time (YYYY-MM-DD HH:MM:SS):" "$(date '+%F %T')") || return
                [[ $t =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}(:[0-9]{2})?$ ]] || { ui_msg "Set time" "Use the format 2026-12-24 14:30:00"; return; }
                run timedatectl set-time "$t" || run date -s "$t" && log "time set to $t" ;;
    esac
}

# ---- language / locale ------------------------------------------------------------
_locale_list() { # every UTF-8 locale the system knows
    { awk '$2 == "UTF-8" {print $1}' /usr/share/i18n/SUPPORTED 2>/dev/null
      locale -a 2>/dev/null | sed -nE 's/^([a-z]{2,3}_[A-Z]{2})\.utf-?8$/\1.UTF-8/ip'; } | grep '_' | sort -u
}

locale_menu() {
    local cur c
    cur=$(localectl status 2>/dev/null | awk -F= '/LANG=/ {print $2; exit}')
    [[ -n $cur ]] || cur=$(awk -F= '/^LANG=/ {gsub(/"/, "", $2); print $2}' /etc/default/locale /etc/locale.conf 2>/dev/null | head -n1)
    c=$(UI_NOTAGS=1 ui_menu "Language (locale)" "Now: ${cur:-not set}
Sets the language of command messages and the date / number format.
English is recommended on servers: error messages are easier to search." \
        en_US.UTF-8 "English - en_US.UTF-8 (recommended)" \
        C.UTF-8     "Minimal - C.UTF-8, always available" \
        th_TH.UTF-8 "Thai - th_TH.UTF-8, Thai date / number format" \
        custom      "Other - choose from the full list") || return
    if [[ $c == custom ]]; then
        local items=() l
        while read -r l; do items+=("$l" ""); done < <(_locale_list)
        c=$(choose "Locale" "Language_COUNTRY" "" "Locale name, e.g. en_GB.UTF-8:" "${items[@]}") || return
        [[ $c =~ ^[A-Za-z_]+(\.[A-Za-z0-9-]+)?(@[a-z]+)?$ ]] || { ui_msg "Locale" "Invalid name."; return; }
    fi
    local norm; norm=$(sed 's/UTF-8/utf8/' <<<"$c")
    if ! grep -qix "$norm\|$c" <<<"$(locale -a 2>/dev/null)"; then
        ui_info "Locale" "Installing $c ..."
        case $(pkg_mgr) in
            apt) command -v locale-gen >/dev/null || run_visible "Installing locales" env DEBIAN_FRONTEND=noninteractive apt-get install -y locales
                 run locale-gen "$c" >/dev/null || return ;;
            dnf) run_visible "Installing language pack" dnf install -y "glibc-langpack-${c%%_*}" ;;
        esac
        grep -qix "$norm\|$c" <<<"$(locale -a 2>/dev/null)" || { ui_msg "Locale" "$c could not be installed."; return; }
    fi
    if command -v update-locale >/dev/null; then run update-locale "LANG=$c" || return
    else run localectl set-locale "LANG=$c" || return; fi
    log "locale -> $c"
    ui_msg "Locale" "Language set to $c. It applies to new logins (log out and in again)."
}

# ---- scheduled tasks (read only) -----------------------------------------------------
scheduled_tasks() {
    local u f
    {
        echo "Programs the server runs automatically on a schedule."
        echo "Cron time = minute hour day month weekday  (* = every)"
        echo
        echo "USER CRONTABS (crontab -e)"
        for f in /var/spool/cron/crontabs/* /var/spool/cron/*; do
            [[ -f $f ]] || continue
            u=${f##*/}
            grep -vE '^\s*(#|$)' "$f" | sed "s/^/  [$u] /"
        done | or_none "none"
        echo
        echo "SYSTEM (/etc/crontab, /etc/cron.d)"
        grep -vhE '^\s*(#|$)|^[A-Z_]+=' /etc/crontab /etc/cron.d/* 2>/dev/null | sed 's/^/  /' | or_none "none"
        echo
        echo "DAILY / WEEKLY / MONTHLY SCRIPTS"
        for d in daily weekly monthly; do
            printf '  %-8s %s\n' "$d" "$(ls /etc/cron.$d 2>/dev/null | grep -v placeholder | xargs)"
        done
        if has_systemd; then
            echo
            echo "SYSTEMD TIMERS (next run first)"
            systemctl list-timers --no-pager 2>/dev/null \
                | awk 'NR > 1 {for (i = 1; i <= NF; i++) if ($i ~ /\.timer$/) {printf "  %-12s %s\n", $2 " " substr($3, 1, 5), $i; break}}' | head -n 25
        fi
    } | ui_text "Scheduled tasks"
}

# ---- power -------------------------------------------------------------------------------
power_menu() {
    local c sched
    sched=$(busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager ScheduledShutdown 2>/dev/null \
        | awk '$3 > 0 {print $2}' | tr -d '"')
    c=$(UI_NOTAGS=1 ui_menu "Power" "Up since: $(uptime -s 2>/dev/null)   ($(uptime -p 2>/dev/null))${sched:+
Scheduled: $sched}" \
        reboot   "Reboot - now or tonight at 03:00 (asks which)" \
        shutdown "Shut down - turn the server OFF" \
        cancel   "Cancel - stop a scheduled reboot / shutdown") || return
    case $c in
        reboot)   opt_reboot ;;
        shutdown) ui_yesno "Shut down" "Turn the server OFF?

It will NOT come back by itself - you need your hosting panel or
physical access to start it again. All websites and services stop." || return
                  ui_yesno "Shut down" "Really shut down $(hostname) now?" || return
                  log "SHUTDOWN"; systemctl poweroff ;;
        cancel)   run shutdown -c && ui_msg "Power" "Scheduled reboot / shutdown cancelled." ;;
    esac
}
