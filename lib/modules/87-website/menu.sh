# shellcheck shell=bash
# =============================================================================
#  87-website/menu.sh - the Website menu and its help
# =============================================================================

wb_address_page() {
    {
        echo "Open this on a device that is logged in to Tailscale as"
        echo "$WB_OWNER:"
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

website_menu() {
    local c del
    while :; do
        if wb_enabled && wb_load; then
            c=$(UI_NOTAGS=1 ui_menu "Website" "ON  $(wb_url)
Opens only for $WB_OWNER" \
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
  Only the Tailscale account you chose. There is no password:
  Tailscale tells the page who is asking. It is not on the internet.
  Other people on your tailnet get "forbidden".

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
HELP
}
