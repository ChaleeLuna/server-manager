# shellcheck shell=bash
# =============================================================================
#  87-website/logs.sh - which logs the website can show, and the text of one.
#  The pages of the Log Viewer menu are reused; every line goes through wb_mask.
# =============================================================================

WB_WEB_LOGS=${WB_WEB_LOGS:-"/var/log/nginx /var/log/apache2 /var/log/httpd"}

_wb_web_logs() { local d f; for d in $WB_WEB_LOGS; do for f in "$d"/*log; do [[ -f $f ]] && echo "$f"; done; done; }

# wb_log_ids  - "<id>\t<group>\t<title>" per log. wb_read only accepts these ids.
wb_log_ids() {
    local f u d a
    printf '%s\t%s\t%s\n' errors main "Errors (24 h)"  system main "System log"  kernel main "Kernel messages" \
        boot main "Boot log"  logins main "Logins"  firewall main "Firewall log"  updates main "Package history" \
        tool main "$APP"
    _wb_web_logs | while IFS= read -r f; do printf 'web:%s\tweb\t%s\n' "$f" "${f#/var/log/}"; done
    for a in $(dp_list_apps); do [[ -f $STATE_DIR/deploy-$a.log ]] && printf 'app:%s\tapp\t%s\n' "$a" "$a"; done
    case $(docker_state) in ready|nocompose)
        docker ps -a --format '{{.Names}}' 2>/dev/null | sort | while IFS= read -r a; do printf 'ct:%s\tcontainer\t%s\n' "$a" "$a"; done ;;
    esac
    has_journal && systemctl list-units --type=service --all --no-legend --plain 2>/dev/null |
        while read -r u _ _ _ d; do
            [[ $u == *.service && $u != server-manager-web-read@* ]] && printf 'svc:%s\tservice\t%s\n' "${u%.service}" "${u%.service}"
        done
    return 0
}

# wb_log <id>  - {id, newest_first, lines}; the id was checked by wb_read
wb_log() {
    local id=$1 n=${LOG_LINES:-300} new=true
    case $id in boot|logins|firewall|updates|app:*) new=false ;; esac     # pages, read from the top
    case $id in
        errors|system|kernel|boot|logins|firewall|updates) "log_$id" ;;
        tool)  tail -n "$n" "$LOG_FILE" ;;
        web:*) tail -n "$n" -- "${id#web:}" ;;
        app:*) tail -n "$n" -- "$STATE_DIR/deploy-${id#app:}.log" ;;
        ct:*)  docker logs --tail "$n" -t "${id#ct:}" 2>&1 ;;
        svc:*) journalctl -u "${id#svc:}" --no-pager -q -n "$n" ;;
    esac | sed -E 's/\x1b\[[0-9;?]*[A-Za-z]//g' | tr -d '\000-\010\013-\037' | cut -c1-20000 | wb_mask | cut -c1-2000 |
        jq -R -s -c --arg id "$id" --argjson new "$new" \
            '{id: $id, newest_first: $new, lines: (rtrimstr("\n") | if . == "" then [] else split("\n") end | if $new then reverse else . end)}'
}
