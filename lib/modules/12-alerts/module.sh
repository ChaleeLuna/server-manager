# shellcheck shell=bash
# =============================================================================
#  Alerts - Telegram messages when something is wrong on the server
# =============================================================================

source_module_files "$(dirname "${BASH_SOURCE[0]}")"

alerts_menu() {
    local c tg state
    command -v curl >/dev/null || { ui_msg "Alerts" "curl is needed to talk to Telegram. Install it first:  apt install curl"; return; }
    while :; do
        alerts_load
        if tg_load; then tg="connected (chat $TG_CHAT)"; else tg="NOT set up - start with 'Connect Telegram'"; fi
        if alerts_enabled; then state="ON, every $AL_INTERVAL min, last check $(alerts_last_run || echo "not yet")"; else state="OFF"; fi
        c=$(UI_NOTAGS=1 ui_menu "Alerts" "Telegram: $tg
Alerts: $state   Active problems: $(alerts_active_count)" \
            setup   "Connect Telegram - bot token and the chat to send alerts to" \
            onoff   "Turn alerts $(alerts_enabled && echo OFF || echo ON) - start or stop the checks" \
            test    "Test message - send one to Telegram now" \
            choose  "Choose alerts - what to watch: disk, RAM, SSH logins ..." \
            limits  "Alert limits - disk %, RAM %, CPU load, repeat time" \
            urls    "Websites to watch ($(wc -w <<<"$URLS")) - alert when a site is down" \
            daily   "Daily report - what needs doing, each day (now: ${DAILY_REPORT:-off})" \
            restore "Restore test - weekly proof backups restore (now: $RESTORE_TEST)" \
            check   "Check now - run every check, send alerts if needed" \
            active  "Active problems - what is wrong right now (only shows)" \
            history "History - alerts sent before (only shows)" \
            help    "Help - how alerts work") || return
        case $c in
            setup)   tg_setup ;;
            onoff)   alerts_toggle ;;
            test)    tg_need || continue
                     if tg_send "✅ <b>$(_al_host)</b>: test message from $APP. Alerts work."; then ui_msg "Test" "Sent - check Telegram."
                     else ui_msg "Test" "Could not send: $TG_LAST_ERROR"; fi ;;
            choose)  alerts_choose ;;
            limits)  alerts_limits ;;
            urls)    alerts_urls ;;
            daily)   alerts_daily ;;
            restore) alerts_restore_menu ;;
            check)   tg_need || continue
                     ui_info "Alerts" "Checking..."
                     alerts_run 2>&1 | ui_text "Check result" ;;
            active)  alerts_active_page ;;
            history) grep -E 'ALERT (sent|resolved)' "$LOG_FILE" 2>/dev/null | tail -n 200 | tac \
                         | or_none "No alerts have been sent yet." | ui_text "Alerts sent (newest first)" ;;
            help)    alerts_help ;;
        esac
    done
}

tg_need() { tg_load && return 0; ui_msg "Alerts" "Connect Telegram first (Connect Telegram)."; return 1; }

tg_setup() {
    local token bot chats chat items=() id name
    ui_msg "Connect Telegram (1/3)" "Create your own bot - it takes one minute:

  1. In Telegram, open  @BotFather  (blue tick) and send:  /newbot
  2. Give it a name, then a username ending in 'bot' (e.g. myserver_bot)
  3. BotFather replies with a TOKEN like  123456789:AAH...xyz
     Copy it - you paste it on the next screen.

The token is like a password: anyone who has it controls the bot.
It is stored only on this server, readable by root only." || return
    token=$(ui_password "Connect Telegram (2/3)" "Paste the bot token (hidden while you type):") || return
    token=$(tr -d '[:space:]' <<<"$token")
    tg_valid_token "$token" || { ui_msg "Telegram" "That does not look like a bot token (format 123456789:AAH...)."; return; }
    TG_TOKEN=$token
    ui_info "Telegram" "Checking the token..."
    bot=$(tg_bot_name)
    [[ -n $bot ]] || { ui_msg "Telegram" "Telegram did not accept the token (wrong token, or no internet)."; TG_TOKEN=""; return; }
    ui_msg "Connect Telegram (3/3)" "Token OK - your bot is @$bot

Now tell the bot where to send alerts:
  - To you:      open  t.me/$bot  in Telegram, press START (or send 'hi')
  - To a group:  add @$bot to the group, then send any message there

Then press OK." || return
    ui_info "Telegram" "Looking for your chat..."
    chats=$(tg_find_chats)
    while read -r id name; do [[ -n $id ]] && items+=("$id" "$name"); done <<<"$chats"
    if (( ${#items[@]} )); then
        chat=$(ui_menu "Telegram" "Send alerts to which chat?" "${items[@]}" manual "Type the chat id myself (not in this list)") || return
    else
        ui_yesno "Telegram" "No message to the bot found yet.
Did you press START / send a message? Choose Yes to type the chat id yourself,
No to go back and try again." || return
        chat=manual
    fi
    if [[ $chat == manual ]]; then
        chat=$(ui_input "Telegram" "Chat id (a number, groups start with -100...):" "") || return
    fi
    tg_valid_chat "$chat" || { ui_msg "Telegram" "Invalid chat id: $chat"; return; }
    TG_CHAT=$chat
    if ! tg_send "✅ <b>$(_al_host)</b> is now connected to $APP alerts."; then
        ui_msg "Telegram" "Could not send to chat $chat: $TG_LAST_ERROR
Nothing was saved."; return
    fi
    tg_save "$TG_TOKEN" "$TG_CHAT"
    [[ -f $AL_CONF ]] || { alerts_defaults; alerts_save; }
    log "telegram connected: bot @$bot chat $TG_CHAT"
    if ! alerts_enabled && ui_yesno "Telegram" "A test message was sent - check Telegram.

Turn alerts ON now? (checks every $AL_INTERVAL minutes: disk, RAM, CPU,
failed services, SSH logins, reboots, security updates)"; then
        _al_turn_on
    fi
}

_al_turn_on() {
    mkdir -p "$AL_STATE"; date +%F >"$AL_STATE/daily_sent"     # first daily report tomorrow
    cat /proc/sys/kernel/random/boot_id >"$AL_STATE/boot_id" 2>/dev/null
    date +%s >"$AL_STATE/last_run"
    if alerts_enable; then ui_msg "Alerts" "Alerts are ON - the server is checked every $AL_INTERVAL minutes."
    else ui_msg "Alerts" "Could not start the timer - see: systemctl status $AL_UNIT.timer"; fi
}

alerts_toggle() {
    if alerts_enabled; then
        ui_yesno "Alerts" "Turn alerts OFF? You will get no messages until you turn them on again." \
            && alerts_disable && ui_msg "Alerts" "Alerts are off."
    else
        tg_need || return
        _al_turn_on
    fi
}

alerts_choose() {
    local sel k
    _on() { (( $1 )) && echo ON || echo OFF; }
    sel=$(UI_NOTAGS=1 ui_checklist "Choose alerts" "Space = tick / untick, Enter = save.
Checks run only while alerts are ON." \
        A_DISK     "Disk almost full (over ${DISK_PCT}%)"              "$(_on "$A_DISK")" \
        A_RAM      "RAM almost full (under ${RAM_FREE_PCT}% free)"     "$(_on "$A_RAM")" \
        A_CPU      "CPU overloaded (load over $LOAD_PER_CORE x cores)" "$(_on "$A_CPU")" \
        A_SWAP     "Swap heavily used (over ${SWAP_PCT}%)"             "$(_on "$A_SWAP")" \
        A_SERVICE  "A service failed / crashed"                         "$(_on "$A_SERVICE")" \
        A_SSHLOGIN "Someone logged in over SSH"                         "$(_on "$A_SSHLOGIN")" \
        A_SSHFAIL  "Many failed SSH logins (attack)"                    "$(_on "$A_SSHFAIL")" \
        A_REBOOT   "Server was rebooted / started"                      "$(_on "$A_REBOOT")" \
        A_OOM      "A program was killed - out of memory"               "$(_on "$A_OOM")" \
        A_UPDATES  "Security updates waiting / reboot needed (daily)"   "$(_on "$A_UPDATES")" \
        A_URLS     "Watched websites are down"                          "$(_on "$A_URLS")" \
        A_DOCKER   "Containers down, restarting or unhealthy"           "$(_on "$A_DOCKER")" \
        A_FORECAST "Disk will be full soon (forecast)"                  "$(_on "$A_FORECAST")") || return
    for k in A_DISK A_RAM A_CPU A_SWAP A_SERVICE A_SSHLOGIN A_SSHFAIL A_REBOOT A_OOM A_UPDATES A_URLS A_DOCKER A_FORECAST; do
        if grep -qx "$k" <<<"$sel"; then printf -v "$k" 1; else printf -v "$k" 0; fi
    done
    alerts_save
    log "alerts: rules changed"
    ui_msg "Alerts" "Saved."
}

alerts_limits() {
    local c v
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "Alert limits" "When should an alert be sent?" \
            DISK_PCT      "Disk limit - alert when the disk is over ${DISK_PCT}% used" \
            RAM_FREE_PCT  "RAM limit - alert when free RAM is under ${RAM_FREE_PCT}%" \
            LOAD_PER_CORE "CPU limit - alert when load is over $LOAD_PER_CORE x cores" \
            SWAP_PCT      "Swap limit - alert when swap is over ${SWAP_PCT}% used" \
            SSHFAIL_COUNT "SSH login limit - $SSHFAIL_COUNT failed logins in $AL_INTERVAL min" \
            REPEAT_HOURS  "Reminder - every $REPEAT_HOURS h while it lasts (0 = never)" \
            FORECAST_DAYS "Disk forecast - alert when full within $FORECAST_DAYS days") || return
        case $c in
            DISK_PCT)      v="% used|70 75 80 85 90 95" ;;
            RAM_FREE_PCT)  v="% free|5 10 15 20 25" ;;
            LOAD_PER_CORE) v="x cores|1 1.5 2 3 4" ;;
            SWAP_PCT)      v="% used|25 50 60 75 90" ;;
            SSHFAIL_COUNT) v="failed logins|10 20 50 100 200" ;;
            REPEAT_HOURS)  v="hours (0 = never)|0 1 3 6 12 24" ;;
            *)             v="days|3 7 14 30 60" ;;
        esac
        # shellcheck disable=SC2086
        v=$(choose_num "Alert limits" "New value for $c (now ${!c}):" "${!c}" "${v%|*}" ${v#*|}) || continue
        case $c in
            LOAD_PER_CORE) [[ $v =~ ^[0-9]{1,2}(\.[0-9])?$ && $v != 0 ]] || { ui_msg "Limits" "Use a number like 1.5 or 2"; continue; } ;;
            DISK_PCT|RAM_FREE_PCT|SWAP_PCT) [[ $v =~ ^[0-9]{1,2}$ && $v -ge 1 ]] || { ui_msg "Limits" "Use a number from 1 to 99"; continue; } ;;
            FORECAST_DAYS) [[ $v =~ ^[0-9]{1,3}$ ]] && (( 10#$v >= 1 && 10#$v <= 365 )) || { ui_msg "Limits" "Use a number from 1 to 365"; continue; }
                          v=$(( 10#$v )) ;;
            *) [[ $v =~ ^[0-9]{1,4}$ ]] || { ui_msg "Limits" "Use a whole number"; continue; } ;;
        esac
        printf -v "$c" '%s' "$v"; alerts_save
    done
}

alerts_urls() {
    local c u items=() rest
    for u in $URLS; do items+=("$u" "Stop watching this address"); done
    c=$(ui_menu "Websites to watch" "Each check opens these addresses. No answer or an error (HTTP 4xx/5xx)
twice in a row = alert 'Website DOWN', and 'resolved' when it is back." \
        "${items[@]}" add "Add a website to watch") || return
    if [[ $c == add ]]; then
        u=$(ui_input "Watch a website" "Full address, e.g. https://example.com/health" "https://") || return
        [[ $u =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~%/?=\&+@#-]*)?$ ]] || { ui_msg "Websites" "Invalid address."; return; }
        ui_info "Websites" "Testing $u ..."
        local code; code=$(curl -s -o /dev/null -L --max-time 15 -w '%{http_code}' "$u")
        [[ $code =~ ^[23] ]] || ui_yesno "Websites" "$u answers $( [[ $code == 000 ]] && echo "nothing" || echo "HTTP $code") right now. Watch it anyway?" || return
        URLS=$(xargs <<<"$URLS $u")
    else
        ui_yesno "Websites" "Stop watching $c?" || return
        rest=""; for u in $URLS; do [[ $u == "$c" ]] || rest+="$u "; done
        URLS=$(xargs <<<"$rest")
    fi
    alerts_save
}

alerts_daily() {
    local t
    t=$(choose_time "Daily report" "A short report every day at this time: what needs doing first
(problems, failed backups, updates), then one line per area
(server time $(date '+%H:%M %Z') now)." "${DAILY_REPORT:-off}" "No daily report") || return
    [[ $t == off ]] && t=""
    DAILY_REPORT=$t; alerts_save
    mkdir -p "$AL_STATE"; [[ $(date +%H:%M) > "$t" ]] && date +%F >"$AL_STATE/daily_sent"
    ui_msg "Daily report" "$( [[ -n $t ]] && echo "Daily report at $t." || echo "Daily report is off.")"
}

alerts_restore_menu() {
    local c t
    while :; do
        alerts_load
        c=$(UI_NOTAGS=1 ui_menu "Restore test" "Each week the newest backups are restored to a test copy and checked.
Last result: $(rt_last || echo "not run yet")
Runs only while alerts are ON." \
            when "When - day and time, or off (now: $RESTORE_TEST)" \
            run  "Run now - test the newest backups (can take a while)") || return
        case $c in
            when) t=$(UI_DEFAULT=${RESTORE_TEST% *} ui_menu "Restore test day" "Now: $RESTORE_TEST (server time $(date '+%a %H:%M %Z'))" \
                      Mon Monday Tue Tuesday Wed Wednesday Thu Thursday Fri Friday Sat Saturday Sun Sunday \
                      off "No weekly test") || continue
                  if [[ $t != off ]]; then
                      c=05:00; [[ $RESTORE_TEST == off ]] || c=${RESTORE_TEST#* }
                      c=$(choose_time "Restore test" "Every $t at" "$c") || continue
                      t="$t $c"
                  fi
                  RESTORE_TEST=$t; alerts_save
                  mkdir -p "$AL_STATE"; date +%s >"$AL_STATE/restore_test_at"      # not at once
                  log "alerts: restore test $t" ;;
            run)  run_visible "Restore test" rt_cli
                  ui_msg "Restore test" "$(rt_last || echo "Nothing to test yet: no database backup here and no server backup with a key.")" ;;
        esac
    done
}

alerts_active_page() {
    local f first
    {
        for f in "$AL_STATE"/active/*; do
            [[ -f $f ]] || continue
            read -r first _ <"$f"
            printf 'since %s   %s\n' "$(date -d "@$first" '+%d %b %H:%M')" "$(sed -n 2p "$f")"
        done | or_none "No active problems."
    } | ui_text "Active problems"
}

alerts_help() {
    ui_text "Help: Alerts" <<'EOF'
HOW IT WORKS
  Every 2 minutes a background job (systemd timer
  server-manager-alerts.timer) checks the server and sends a
  Telegram message when something is wrong:
    PROBLEM    when it starts       (e.g. disk 92% full)
    STILL      every few hours while it lasts (Alert limits > Reminder)
    RESOLVED   when it is fixed
  Events (SSH login, reboot, out-of-memory kill) are sent once.
  Nothing below runs while alerts are OFF.

CONTAINERS
  A container is DOWN when it should restart on its own
  (restart policy always / unless-stopped / on-failure) but
  crashed or was killed for memory. A clean stop is not down,
  and Docker > Containers > Stop or Database > Stop are
  remembered as on purpose until Start, Restart or a deploy.
  Also: restarting 3+ times in 10 min, a failing healthcheck,
  this tool's PostgreSQL / cloudflared missing, Docker down.

DISK FORECAST
  Disk use is noted once a day. From the last 14 days the
  growth per day gives "full in about N days"; an alert comes
  when that is under the limit (Alert limits). It needs 3 days
  of data first. Also in Disk Manager > Disks and partitions.

RESTORE TEST
  Once a week (default Sun 05:00) the newest dump of each
  database is restored into a copy named smtest_<db>, its
  tables are counted, and the copy is dropped again. Your
  real databases are never touched. The newest server backup
  is opened with its key and its parts are checked.
  Skipped: dumps over 5 GB, or less free disk than 2 x the
  dump + 500 MB. The whole test stops after 2 hours.
  A failure is sent at once; all good is only in the report.

MORNING REPORT
  Daily report sends a short list: what needs doing first,
  then one line each for backups, restore test, disk,
  containers and updates.

SETUP
  Connect Telegram: create a bot with @BotFather, paste the token,
  press START in the bot. Use a group to alert several people.

WHERE THINGS ARE
  Token / chat     /etc/server-manager/telegram.conf  (root only)
  Settings         /etc/server-manager/alerts.conf
  State            /var/lib/server-manager/alerts
  Job log          journalctl -u server-manager-alerts

GOOD TO KNOW
  - The job runs this tool's folder: if you move the folder, turn
    alerts OFF and ON again.
  - A dead server cannot send anything. To know when the whole
    server is down, use an outside service (e.g. UptimeRobot).
  - SSH login alerts include your own logins - that is on purpose:
    a login you did not make is worth knowing about at once.
EOF
}

register_module "Alerts" "Telegram alerts: disk, RAM, logins, services" alerts_menu
