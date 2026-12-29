# shellcheck shell=bash
# =============================================================================
#  87-website/menu.sh - the Website menu and its help
# =============================================================================

wb_address_page() {
    {
        echo "Open this on a device that is logged in to Tailscale as"
        echo "$WB_OWNER, then log in as $WB_LOGIN:"
        echo
        echo "  $(wb_url)"
        echo
        if command -v qrencode >/dev/null; then qrencode -t UTF8 "$(wb_url)"; echo; fi
        echo "On a phone, Add to Home Screen in the browser makes it an app."
    } | ui_text "Website"
}

wb_status_text() {
    echo "Address    : $(wb_url)"
    echo "Opens for  : $WB_OWNER"
    echo "Log in     : $(wb_has_login && echo "$WB_LOGIN, $(wb_sessions list | grep -c .) device(s) logged in" || echo "NOT SET - see User name and password")"
    echo "Page       : $(systemctl is-active "$WB_UNIT.service" 2>/dev/null)"
    echo "Reader     : $(systemctl is-active "$WB_READ.socket" 2>/dev/null)"
    echo "Answers    : $(WB_WAIT=1 wb_healthy && echo yes || echo "NO - try Restart")"
    echo "Tailscale  : $(tailscale serve status --json 2>/dev/null | jq -e --arg p "$WB_PORT" '.TCP[$p]' >/dev/null 2>&1 && echo "serves port $WB_PORT" || echo "does NOT serve port $WB_PORT - turn the website off and on")"
    echo "History    : $(du -sh "$WB_HISTORY" 2>/dev/null | cut -f1) in $WB_HISTORY"
    echo
    echo "LAST MESSAGES"
    journalctl -u "$WB_UNIT" -n 15 --no-pager -q 2>/dev/null | or_none "none"
}

wb_account() {
    local o
    wb_load
    o=$(ui_input "Allowed account" "The Tailscale log in name that may open the website:" "$WB_OWNER") || return
    wb_valid_owner "$o" || { ui_msg "Allowed account" "That is not a Tailscale log in name (name@example.com)."; return; }
    [[ $o == "$WB_OWNER" ]] && return
    WB_OWNER=$o; wb_save
    log "website: allowed account is now $o"
    wb_restart
}

wb_change_login() {
    wb_load; wb_ask_login || return
    wb_save; wb_restart; wb_sessions kick all
    log "website: user name and password changed"
    ui_msg "User name and password" "Saved. Every device has to log in again."
}

wb_sessions_menu() {
    local t="Logged in devices" rows c id at used dev ip items
    while :; do
        rows=$(wb_sessions list)
        [[ -n $rows ]] || { ui_msg "$t" "No device is logged in."; return; }
        items=()
        while IFS=$'\t' read -r id at used dev ip; do
            items+=("$id" "$dev${ip:+  $ip}  used $(date -d "@$used" '+%d %b %H:%M'), since $(date -d "@$at" '+%d %b %Y')")
        done <<<"$rows"
        c=$(UI_NOTAGS=1 ui_menu "$t" "They stay logged in until you log them out here
or change the password. Choose one to log it out." "${items[@]}" all "Log out ALL devices") || return
        if [[ $c == all ]]; then ui_yesno "$t" "Log out all devices?" || continue
        else ui_yesno "$t" "Log out this device?

$(awk -F'\t' -v i="$c" '$1 == i {print $4 "  " $5}' <<<"$rows")" || continue; fi
        wb_sessions kick "$c"
        log "website: logged out $([[ $c == all ]] && echo "all devices" || echo "one device")"
    done
}

website_menu() {
    local c del
    while :; do
        if wb_enabled && wb_load; then
            c=$(UI_NOTAGS=1 ui_menu "Website" "ON  $(wb_url)
Opens only for $WB_OWNER$(wb_has_login || echo "
NO PASSWORD SET - it shows nothing until you set one")" \
                sessions "Logged in devices - see them, log one out" \
                login   "User name and password - change them" \
                address "Address - show it again" \
                status  "Status - is it running, last messages" \
                account "Allowed account - who may open it" \
                restart "Restart - when it does not answer" \
                off     "Turn off - remove the website" \
                help    "Help - what it shows and who can see it") || return
        else
            c=$(UI_NOTAGS=1 ui_menu "Website" "OFF
A private page about this server for your phone, through Tailscale" \
                on      "Turn on - make the page and show its address" \
                help    "Help - what it shows and who can see it") || return
        fi
        case $c in
            on)      wb_on ;;
            address) wb_address_page ;;
            status)  wb_status_text | ui_text "Website status" ;;
            sessions) wb_sessions_menu ;;
            login)   wb_change_login ;;
            account) wb_account ;;
            restart) wb_restart
                     if wb_healthy; then ui_msg "Website" "The website is running."
                     else ui_msg "Website" "It does not answer. See: Website > Status."; fi ;;
            off)     ui_yesno "Website" "Turn off the website?" || continue
                     del=no; ui_yesno "Website" "Also delete its CPU and RAM history?" && del=yes
                     wb_off "$del"; ui_msg "Website" "The website is off." ;;
            help)    website_help ;;
        esac
    done
}

website_help() {
    ui_text "Help: Website" <<'HELP'
WHAT IT IS
  A page that shows what these menus show: state, CPU, RAM, disk,
  apps, Docker, databases, security, logs, alerts, backups, updates.
  It only shows. Nothing on it can change the server.

WHO CAN OPEN IT
  Two things are needed: the Tailscale account you chose, and the
  user name and password. It is not on the internet. Other people on
  your tailnet get "forbidden" and never see the log in page.
  After 5 wrong passwords each new try has to wait, up to 15 minutes.

STAYING LOGGED IN
  A device stays logged in, also after a restart or an update, until
  you log it out in Website > Logged in devices or change the password.
  Browsers forget a page that is not opened for 400 days.

SECRETS
  Values from .env, database passwords, tokens and the backup key are
  replaced by ***. A program that writes some other secret into its
  own log cannot be recognised - look at Logs on the page once.

HOW IT RUNS
  The page runs as a user without rights. It asks a small reader,
  which may only read a fixed list of things.
  CPU and RAM are kept for 30 days in /var/lib/server-manager-web.

IT DOES NOT OPEN
  1. Is Tailscale connected on your phone?
  2. Is it the right account?   Website > Allowed account
  3. Website > Status, then Restart
  Forgot the password?          Website > User name and password
HELP
}
