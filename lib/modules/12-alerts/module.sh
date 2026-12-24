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
            daily   "Daily report - one summary a day (now: ${DAILY_REPORT:-off})" \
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
    sel=$(UI_NOTAGS=1 ui_checklist "Choose alerts" "Space = tick / untick, Enter = save." \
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
        A_URLS     "Watched websites are down"                          "$(_on "$A_URLS")") || return
    for k in A_DISK A_RAM A_CPU A_SWAP A_SERVICE A_SSHLOGIN A_SSHFAIL A_REBOOT A_OOM A_UPDATES A_URLS; do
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
            REPEAT_HOURS  "Reminder - every $REPEAT_HOURS h while it lasts (0 = never)") || return
        v=$(ui_input "Alert limits" "New value for $c (now ${!c}):" "${!c}") || continue
        case $c in
            LOAD_PER_CORE) [[ $v =~ ^[0-9]{1,2}(\.[0-9])?$ && $v != 0 ]] || { ui_msg "Limits" "Use a number like 1.5 or 2"; continue; } ;;
            DISK_PCT|RAM_FREE_PCT|SWAP_PCT) [[ $v =~ ^[0-9]{1,2}$ && $v -ge 1 ]] || { ui_msg "Limits" "Use a number from 1 to 99"; continue; } ;;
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
    t=$(ui_input "Daily report" "A summary of the server (like Monitor > Overview) every day at
this time (HH:MM, server time $(date '+%H:%M %Z')). Empty = no daily report." "$DAILY_REPORT") || return
    [[ -z $t || $t =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || { ui_msg "Daily report" "Use HH:MM, e.g. 08:00"; return; }
    DAILY_REPORT=$t; alerts_save
    mkdir -p "$AL_STATE"; [[ $(date +%H:%M) > "$t" ]] && date +%F >"$AL_STATE/daily_sent"
    ui_msg "Daily report" "$( [[ -n $t ]] && echo "Daily report at $t." || echo "Daily report is off.")"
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
