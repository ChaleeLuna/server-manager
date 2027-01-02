# shellcheck shell=bash
# =============================================================================
#  47-deploy/menu.sh - the Deploy menu and its sub-menus
# =============================================================================

dp_menu_header() {
    local n cf ts
    n=$(dp_list_apps | grep -c .)
    if dp_cf_ready; then cf="connected${CF_TUNNEL_NAME:+ ($CF_TUNNEL_NAME)}"; else cf="not set up"; fi
    if dp_ts_installed && ts=$(dp_ts_dnsname); then :; else ts="not set up"; fi
    echo "$n app(s) · Cloudflare: $cf · Tailscale: $ts"
}

dp_menu() {
    local c
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "Deploy" "$(dp_menu_header)
Push to GitHub -> the app's runner here -> --deploy -> online + Telegram" \
            apps     "Apps - list, add, edit, .env, remove" \
            now      "Deploy again - after changing .env or settings, or to retry" \
            rollback "Rollback - go back to an earlier version of an app" \
            logs     "Logs - deploy history, last deploy output, app logs" \
            cf       "Cloudflare - API token, tunnel, quick test link" \
            ts       "Tailscale - install, log in, status" \
            help     "Help - how deploys work, what to put in the repo") || return
        case $c in
            apps)     dp_apps_menu ;;
            now)      dp_deploy_now_menu ;;
            rollback) dp_rollback_menu ;;
            logs)     dp_logs_menu ;;
            cf)       dp_cf_menu ;;
            ts)       dp_ts_menu ;;
            help)     dp_help ;;
        esac
    done
}

# dp_app_line <app>  - "<mode> · <runner> · last: <result> <date>"
dp_app_line() {
    local last
    ( dp_app_load "$1" || exit
      last=$(awk -F'\t' -v a="$1" '$2 == a {r = $4; d = substr($1, 1, 16)} END {if (r != "") print r, d; else print "-"}' "$DP_HISTORY" 2>/dev/null)
      echo "$(dp_modes) · $(dp_runner_state "$1") · last: ${last:--}" )
}

# dp_pick_app <title> [text]  - tagged picker, prints the app name
dp_pick_app() {
    local items=() a
    for a in $(dp_list_apps); do items+=("$a" "$(dp_app_line "$a")"); done
    (( ${#items[@]} )) || { ui_msg "$1" "There is no app yet. Use: Apps > Add app."; return 1; }
    ui_menu "$1" "${2:-Pick an app}" "${items[@]}"
}

dp_add_menu() {
    local c
    c=$(UI_NOTAGS=1 ui_menu "Add app" "Where does the repo come from?" \
        template "From template - a repo made from one of the web app templates" \
        other    "Other repo - answer every setting") || return
    case $c in
        template) dp_add_from_template ;;
        other)    dp_add_app ;;
    esac
}

dp_apps_menu() {
    local c a
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "Apps" "$(dp_list_apps | grep -c .) app(s)" \
            list   "List apps - is each one online, last deploy, details" \
            create "Create app - new GitHub repo, database, first deploy, online" \
            add    "Add app - a GitHub repo that already exists" \
            env    "Edit .env - add, change or delete variables of an app" \
            edit   "Edit app - branch, mode, address, database, limits, runner" \
            remove "Remove app - stop it and delete its settings") || return
        case $c in
            list)   dp_list_menu ;;
            create) dp_create_app ;;
            add)    dp_add_menu ;;
            env)    a=$(dp_pick_app "Edit .env") && dp_env_menu "$a" ;;
            edit)   a=$(dp_pick_app "Edit app") && dp_edit_app "$a" ;;
            remove) a=$(dp_pick_app "Remove app") && dp_remove_app "$a" ;;
        esac
    done
}

dp_deploy_now_menu() {
    local a
    a=$(dp_pick_app "Deploy again" "Uses the code already on this server. New code: push, it deploys by itself") || return
    run_visible "Deploy $a" dp_deploy "$a"
}

dp_rollback_menu() {
    local a items=() r line rel
    a=$(dp_pick_app "Rollback") || return
    dp_app_load "$a" || return
    for r in $(dp_releases); do
        line=$(awk -F'\t' -v a="$a" -v s="$(dp_rel_sha "$r")" '$2 == a && $3 == s {x = $4} END {print x}' "$DP_HISTORY" 2>/dev/null)
        [[ $r == "$(dp_current)" ]] && line="${line:+$line, }live now"
        items+=("$r" "$(dp_rel_sha "$r") ${line:--}")
    done
    (( ${#items[@]} )) || { ui_msg "Rollback" "$a has no releases yet."; return; }
    rel=$(ui_menu "Rollback" "Releases of $a, newest first" "${items[@]}") || return
    ui_yesno "Rollback" "Run release $rel of $a again?" || return
    run_visible "Rollback $a" dp_rollback "$a" "$rel"
}

dp_history_text() {
    [[ -s $DP_HISTORY ]] || { echo "No deploys yet."; return; }
    tac "$DP_HISTORY" | awk -F'\t' '{printf "%-19s %-14s %-8s %-12s %s\n", $1, $2, $3, $4, $5}'
}

# dp_failed_menu <app>  - choose one of the kept error logs
dp_failed_menu() {
    local app=$1 f items
    while :; do
        items=()
        while read -r f; do
            [[ -n $f ]] || continue
            items+=("$f" "${f:0:4}-${f:4:2}-${f:6:2} ${f:9:2}:${f:11:2}  $(sed -n 's/^FAILED: //p' "$DP_ERRORS/$app/$f" | head -n1 | cut -c1-60)")
        done < <(dp_error_logs "$app")
        (( ${#items[@]} )) || { ui_msg "Failed deploys" "No failed deploy of $app is kept."; return; }
        f=$(UI_NOTAGS=1 ui_menu "Failed deploys" "Failed deploys of $app, newest first" "${items[@]}") || return
        ui_text "$app $f" <"$DP_ERRORS/$app/$f"
    done
}

dp_logs_menu() {
    local c a rel
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "Logs" "Secrets from .env show as ***" \
            history "Deploy history - newest first, all apps" \
            last    "Last deploy output - one app" \
            failed  "Failed deploys - the error log of each, the last 10 per app" \
            app     "App logs - last 200 lines of an app") || return
        case $c in
            history) dp_history_text | ui_text "Deploy history" ;;
            last)    a=$(dp_pick_app "Last deploy output") &&
                     { cat "$STATE_DIR/deploy-$a.log" 2>/dev/null || echo "No deploy yet."; } | ui_text "Last deploy of $a" ;;
            failed)  a=$(dp_pick_app "Failed deploys") && dp_failed_menu "$a" ;;
            app)     a=$(dp_pick_app "App logs") && dp_app_load "$a" && {
                         rel=$(dp_current)
                         if [[ -z $rel ]]; then echo "$a is not running yet."
                         else dp_compose "$(dp_rel_dir)/$rel" logs --no-color --tail 200 2>&1 | dp_mask "$a"; fi
                     } | ui_text "Logs of $a" ;;
        esac
    done
}

_dp_cf_status_text() {
    if ! dp_cf_ready; then echo "Cloudflare is not connected."; return; fi
    echo "Tunnel:  $CF_TUNNEL_NAME ($CF_TUNNEL_ID)"
    echo "cloudflared: $(docker inspect -f '{{.State.Status}}' "$DP_CFD_CT" 2>/dev/null || echo "not running")"
    echo; echo "Domains the token sees:"
    if dp_cf_zones >/dev/null 2>&1; then awk '{print "  " $2}' <<<"$DP_CF_ZONES"
    else echo "  (could not ask Cloudflare: $DP_CF_ERROR)"; fi
    echo; echo "Routes:"
    dp_cf_ingress_json | jq -r '.config.ingress[] | select(.hostname) | "  https://\(.hostname)  ->  \(.service)"'
}

dp_cf_menu() {
    local c tok a s url text q
    while :; do
        text="Public apps go online through one Cloudflare Tunnel for this server."
        q=$(dp_quick_list | paste -sd, - | sed 's/,/, /g')
        [[ -n $q ]] && text+=$'\n'"Test links up: $q"
        c=$(UI_NOTAGS=1 ui_menu "Cloudflare" "$text" \
            connect    "Connect - paste a Cloudflare API token" \
            status     "Status - domains, tunnel, routes" \
            quick      "Quick test link - a temporary trycloudflare.com address" \
            stopquick  "Stop test link - remove a quick test link" \
            disconnect "Disconnect - remove the tunnel and this tool's DNS records") || return
        case $c in
            connect)
                tok=$(ui_password "Cloudflare" "API token (see Help for how to make one):") || continue
                [[ -n $tok ]] || continue
                ui_info "Cloudflare" "Checking the token and setting up the tunnel..."
                if dp_cf_connect "$tok"; then ui_msg "Cloudflare" "Connected. Tunnel $CF_TUNNEL_NAME is running."
                else ui_msg "Cloudflare" "Not connected: $DP_CF_ERROR"; fi ;;
            status) _dp_cf_status_text | ui_text "Cloudflare status" ;;
            quick)
                a=$(dp_pick_app "Quick test link") || continue
                dp_app_load "$a" || continue
                dp_site_list | cut -d'|' -f3 | grep -qx public || { ui_msg "Quick test link" "$a is not in public mode. Change it in Apps > Edit app first."; continue; }
                s=$(_dp_pick_site "Quick test link" public) || continue
                ui_info "Quick test link" "Starting a test link for $a..."
                if url=$(dp_quick_start "$a" "$s"); then
                    dp_notify ok "Quick test link for $a: $url"
                    ui_msg "Quick test link" "$url
For testing only - the address changes every time it starts."
                else ui_msg "Quick test link" "No address came back. Is $a deployed and running?"; fi ;;
            stopquick)
                a=$(dp_pick_app "Stop test link") || continue
                dp_quick_stop_all "$a"; ui_msg "Quick test link" "Stopped." ;;
            disconnect)
                ui_yesno "Cloudflare" "Disconnect? Public apps go offline and this tool's DNS records are deleted." || continue
                local del=no; ui_yesno "Cloudflare" "Also delete the tunnel in Cloudflare?" && del=yes
                if dp_cf_disconnect "$del"; then ui_msg "Cloudflare" "Disconnected."
                else ui_msg "Cloudflare" "Disconnected here, but $DP_CF_ERROR"; fi ;;
        esac
    done
}

dp_ts_menu() {
    local c
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "Tailscale" "Private apps: https://<this server>.<tailnet>.ts.net:<port>" \
            install "Install - Tailscale on this server" \
            login   "Log in - link this server to your tailnet" \
            status  "Status - name, tailnet, served ports") || return
        case $c in
            install) dp_ts_install ;;
            login)   dp_ts_installed && dp_ts_login || ui_msg "Tailscale" "Install Tailscale first." ;;
            status)  { if dp_ts_installed; then
                           echo "Name: $(dp_ts_dnsname || echo "not logged in")"; echo
                           tailscale serve status 2>&1; echo
                           echo "HTTPS needs HTTPS Certificates turned on in the Tailscale admin console (DNS page)."
                       else echo "Tailscale is not installed."; fi; } | ui_text "Tailscale status" ;;
        esac
    done
}
