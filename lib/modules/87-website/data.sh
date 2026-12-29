# shellcheck shell=bash
# =============================================================================
#  87-website/data.sh - the reader behind the website:  server-manager.sh --web-read
#  One line in (a topic, or "log <id>"), one JSON object out. The line only ever
#  gets compared with a fixed list; it is never part of a path or a command.
#  Nothing here changes the server.
# =============================================================================

WB_TOPICS=(system disks services ports procs apps docker dockerdisk databases security
           alerts backups drive updates logs)

# wb_read  - {"ok":true,"data":...} or {"ok":false,"error":"unknown|failed"}
wb_read() {
    local line="" t out
    IFS= read -r -t 5 -n 400 line || [[ -n $line ]] || { _wb_no unknown; return; }
    # the menus' pages print here instead of on a screen
    ui_text() { cat; }
    ui_msg()  { printf '%s\n' "$2"; }
    ui_info() { :; }
    if [[ $line == "log "* ]]; then
        wb_log_ids | cut -f1 | grep -qxF -- "${line#log }" || { _wb_no unknown; return; }
        out=$(wb_log "${line#log }" 2>/dev/null)
    else
        for t in "${WB_TOPICS[@]}"; do [[ $line == "$t" ]] && break; t=""; done
        [[ -n $t ]] || { _wb_no unknown; return; }
        out=$("wb_t_$t" 2>/dev/null)
    fi
    [[ -n $out ]] && jq -c '{ok: true, data: .}' 2>/dev/null <<<"$out" || _wb_no failed
}
_wb_no() { printf '{"ok":false,"error":"%s"}\n' "$1"; }

# _wb_rows <field[:n|:b]>...  - tab separated lines -> JSON list; n = number or null, b = 1 is true
_wb_rows() {
    jq -R -s -c '[split("\n")[] | select(length > 0) | split("\t") as $v
        | reduce ($ARGS.positional | to_entries[]) as $f ({};
            ($f.value | split(":")) as $k | ($v[$f.key] // "") as $x
            | .[$k[0]] = (if $k[1] == "n" then ($x | tonumber? // null) elif $k[1] == "b" then $x == "1" else $x end))]' --args "$@"
}
_wb_01() { if "$@" >/dev/null 2>&1; then echo true; else echo false; fi; }
_wb_lines() { jq -R -s -c '[split("\n")[] | select(length > 0)]'; }

# ---- the server ----------------------------------------------------------------------------
wb_t_system() {
    local ifaces admins u _r tasks
    ifaces=$(ip -br addr 2>/dev/null | awk '$1 !~ /^(lo|veth|br-)/ && ($2 != "DOWN" || NF > 2) {
        a = ""; for (i = 3; i <= NF; i++) a = a (i > 3 ? " " : "") $i; sub(/@.*/, "", $1); print $1 "\t" $2 "\t" a}' | _wb_rows name state addr)
    admins=$(while IFS='|' read -r u _r; do is_sudo "$u" && echo "$u"; done < <(collect_users) | _wb_lines)
    tasks=$(scheduled_tasks | wb_mask | jq -R -s .)
    jq -n --arg hostname "$(hostname)" --arg os "$(os_name)" --arg kernel "$(uname -r)" \
        --argjson uptime "$(cut -d. -f1 /proc/uptime)" --arg timezone "$(current_tz)" --argjson synced "$(_wb_01 time_synced)" \
        --arg machine "$(virt_name)" --argjson cores "$(cores)" --arg public_ip "$(cached publicip 3600 public_ip)" \
        --arg gateway "$(default_gw)" --arg dns "$(dns_servers)" --argjson ifaces "${ifaces:-[]}" --argjson admins "${admins:-[]}" \
        --slurpfile tasks <(echo "$tasks") --arg version "$VERSION" '$ARGS.named | .tasks = .tasks[0]'
}

wb_t_disks() {
    local m u s st a _b items hist
    items=$(while read -r m u s; do
                [[ -n $m ]] || continue
                read -r st a _b < <(al_forecast "$m")
                printf '%s\t%s\t%s\t%s\t%s\n' "$m" "$u" "$s" "$st" "$([[ $st == grow ]] && echo "$a")"
            done < <(_al_disk_bytes) | _wb_rows mount used:n size:n forecast days:n)
    hist=$(tail -n 400 "$(_al_fc_file)" 2>/dev/null | tr ' ' '\t' | _wb_rows day mount used:n size:n)
    alerts_load
    jq -n --argjson items "$items" --argjson history "${hist:-[]}" --argjson limit "$DISK_PCT" \
        --argjson forecast_days "$FORECAST_DAYS" '$ARGS.named'
}

wb_t_services() {
    local failed running u d
    failed=$(failed_services | sed 's/\.service$//' | _wb_lines)
    running=$(has_systemd && systemctl list-units --type=service --state=running --no-legend --plain 2>/dev/null |
        while read -r u _ _ _ d; do [[ $u == *.service ]] && printf '%s\t%s\n' "${u%.service}" "$d"; done |
        grep -v '^server-manager-web-read@' | _wb_rows name desc)
    jq -n --argjson systemd "$(_wb_01 has_systemd)" --argjson failed "${failed:-[]}" --argjson running "${running:-[]}" '$ARGS.named'
}

wb_t_ports() {
    local items proto port scope prog
    items=$(while read -r proto port scope prog; do
                [[ -n $port ]] || continue
                printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$port" "$proto" "$(port_name "$port" "$proto")" "$scope" "$prog" \
                    "$([[ $scope == public ]] && firewall_state_for "$proto" "$port")"
            done < <(listening_ports) | _wb_rows port:n proto name scope program rule)
    jq -n --argjson firewall "$(_wb_01 ufw_active)" --argjson items "$items" '$ARGS.named'
}

# program names only: arguments can hold passwords
_wb_ps() { ps -eo pid=,user=,pcpu=,pmem=,rss=,comm= --sort="-$1" | head -n 12 |
           awk '{c = $6; for (i = 7; i <= NF; i++) c = c " " $i; print $1 "\t" $2 "\t" $3 "\t" $4 "\t" $5 "\t" c}' |
           _wb_rows pid:n user cpu:n mem:n rss_kb:n name; }
wb_t_procs() {
    local who
    who=$(who 2>/dev/null | awk '{from = "console"; if ($NF ~ /^\(/) {from = $NF; gsub(/[()]/, "", from)}
              t = "?"; for (i = 3; i <= NF; i++) if ($i ~ /^[0-9]?[0-9]:[0-9][0-9]$/) t = $(i - 1) " " $i
              print $1 "\t" $2 "\t" from "\t" t}' | _wb_rows user tty from since)
    jq -n --argjson cpu "$(_wb_ps pcpu)" --argjson ram "$(_wb_ps rss)" --argjson sessions "${who:-[]}" '$ARGS.named'
}

# ---- Docker, apps, databases ---------------------------------------------------------------
# _wb_containers  - name state restarting exit oom health policy project service image, "|" between
_wb_containers() {
    local ids; ids=$(docker ps -aq 2>/dev/null); [[ -n $ids ]] || return 0
    # shellcheck disable=SC2086
    docker inspect -f '{{.Name}}|{{.State.Status}}|{{.State.Restarting}}|{{.State.ExitCode}}|{{.State.OOMKilled}}|{{if .State.Health}}{{.State.Health.Status}}{{end}}|{{.HostConfig.RestartPolicy.Name}}|{{index .Config.Labels "com.docker.compose.project"}}|{{index .Config.Labels "com.docker.compose.service"}}|{{.Config.Image}}' $ids 2>/dev/null | sed 's#^/##; s/<no value>//g'
}

wb_t_docker() {
    local st list="" n s re code oom health pol proj _svc img ports cpu mem open="[]" down
    st=$(docker_state)
    if [[ $st == ready || $st == nocompose ]]; then
        ports=$(docker ps -a --format '{{.Names}}|{{.Ports}}' 2>/dev/null)
        _dk_stats_fresh
        list=$(while IFS='|' read -r n s re code oom health pol proj _svc img; do
                [[ -n $n ]] || continue
                cpu="" mem=""
                [[ $s == running ]] && IFS='|' read -r _ cpu mem < <(awk -F'|' -v n="$n" '$1 == n {print; exit}' <<<"$DK_STATS")
                down=0; { [[ $re == true ]] || al_ct_down "$s" "$pol" "$n" "$oom" "$code"; } && down=1
                printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$n" "$s" "$health" "$cpu" "${mem%% /*}" \
                    "$(_dk_host_ports "$(awk -F'|' -v n="$n" '$1 == n {print $2; exit}' <<<"$ports")")" "$(dk_owner "$n" "$proj")" "$img" "$down" \
                    "$(docker_stopped_on_purpose "$n" && echo 1)"
            done < <(_wb_containers) | _wb_rows name state health cpu mem ports owner image down:b on_purpose:b)
        open=$(dk_open_ports | _wb_rows container port)
    fi
    jq -n --arg state "$st" --argjson containers "${list:-[]}" --argjson open_ports "${open:-[]}" '$ARGS.named | .containers |= sort_by(.state != "running", .name)'
}

# _wb_app_state <docker state> <containers>  - for the loaded app:
# up | starting | unhealthy | down | stopped | new | unknown
_wb_app_state() {
    [[ $1 == ready || $1 == nocompose ]] || { echo unknown; return; }
    [[ -n $(dp_current) ]] || { echo new; return; }
    local n s re code oom health pol proj svc _img main="" bad="" st=up
    while IFS='|' read -r n s re code oom health pol proj svc _img; do
        [[ $proj == "sm-$APP_NAME" ]] || continue
        if [[ -z $APP_SERVICE || $svc == "$APP_SERVICE" ]]; then
            if [[ $s == running ]]; then main=up
            elif [[ -z $main ]]; then docker_stopped_on_purpose "$n" && main=stopped; fi
        fi
        { [[ $re == true ]] || al_ct_down "$s" "$pol" "$n" "$oom" "$code"; } && bad=1
        [[ $health == unhealthy ]] && st=unhealthy
        [[ $health == starting && $st == up ]] && st=starting
    done <<<"$2"
    if [[ $main == stopped ]]; then echo stopped
    elif [[ -n $bad || -z $main ]]; then echo down
    else echo "$st"; fi
}

wb_t_apps() {
    local st cts a apps hist
    st=$(docker_state); cts=$(_wb_containers)
    apps=$(for a in $(dp_list_apps); do
               ( dp_app_load "$a" || exit
                 printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$a" "$APP_MODE" "$(dp_url)" "$APP_REPO" "$APP_BRANCH" \
                     "$(_wb_app_state "$st" "$cts")" "$(dp_rel_sha "$(dp_current)")" \
                     "$(awk -F'\t' -v a="$a" '$2 == a {l = $1 "\t" $4} END {print l}' "$DP_HISTORY" 2>/dev/null)" )
           done | _wb_rows name mode url repo branch state sha last_at last_result)
    hist=$(tail -n 50 "$DP_HISTORY" 2>/dev/null | wb_mask | _wb_rows at app sha result text)
    jq -n --arg docker "$st" --argjson apps "$apps" --argjson history "${hist:-[]}" '$ARGS.named | .history |= reverse'
}

wb_t_dockerdisk() {
    local st items="" logs="" ty n a s r
    st=$(docker_state)
    if [[ $st == ready || $st == nocompose ]]; then
        items=$(while IFS='|' read -r ty n a s r; do
                    [[ -n $ty ]] && printf '%s\t%s\t%s\t%s\t%s\n' "$ty" "$n" "$a" "$(dk_to_bytes "$s")" "$(dk_to_bytes "$r")"
                done < <(_dk_df 2>/dev/null) | _wb_rows type count:n active:n bytes:n free:n)
        logs=$(dk_log_files | sort -t'|' -k3,3nr | head -n 20 | awk -F'|' '{print $1 "\t" $3}' | _wb_rows name bytes:n)
    fi
    jq -n --arg state "$st" --argjson items "${items:-[]}" --argjson logs "${logs:-[]}" '$ARGS.named'
}

# state: none (not installed) | stopped (Docker or PostgreSQL) | healthy | starting | unhealthy
wb_t_databases() {
    local st=none items=""
    db_load
    if db_installed; then
        case $(docker_state) in ready|nocompose) st=$(db_state); st=${st:-stopped} ;; *) st=stopped ;; esac
        if [[ $st == healthy ]]; then
            items=$(db_sql <<<"SELECT d.datname || '|' || pg_database_size(d.datname) || '|' || (SELECT count(*) FROM pg_stat_activity a WHERE a.datname = d.datname)
                               FROM pg_database d WHERE NOT d.datistemplate AND d.datname <> 'postgres' ORDER BY 1;" | tr '|' '\t' | _wb_rows name bytes:n conns:n)
        fi
    fi
    jq -n --arg state "$st" --arg image "$DB_IMAGE" --arg address "127.0.0.1:$DB_PORT" --argjson items "${items:-[]}" '$ARGS.named'
}

# ---- security, alerts, backups, updates ----------------------------------------------------
wb_t_security() {
    local i items jails pw root n ips fw
    sec_scan
    items=$(for i in "${!SEC_IDS[@]}"; do printf '%s\t%s\t%s\n' "${SEC_IDS[i]}" "${SEC_LEVELS[i]}" "${SEC_TITLES[i]}"; done | _wb_rows id level title)
    jails=$(f2b_running && for i in $(f2b_jails); do printf '%s\t%s\n' "$i" "$(f2b_banned "$i" | xargs)"; done | _wb_rows name banned)
    read -r pw root < <(cached sshmodes 300 ssh_login_modes)
    read -r n ips < <(cached sshfails 300 ssh_fail_stats)
    fw=$(ufw_installed && firewall_status)
    jq -n --argjson items "$items" --argjson jails "${jails:-[]}" --arg pw "${pw:--}" --arg root "${root:--}" \
        --argjson fails "${n:-0}" --argjson ips "${ips:-0}" --arg rules "$fw" \
        --argjson fwi "$(_wb_01 ufw_installed)" --argjson fwa "$(_wb_01 ufw_active)" \
        --argjson f2i "$(_wb_01 f2b_installed)" --argjson f2r "$(_wb_01 f2b_running)" \
        '{items: $items, firewall: {installed: $fwi, active: $fwa, rules: $rules},
          fail2ban: {installed: $f2i, running: $f2r, jails: ($jails | map(.banned |= (split(" ") | map(select(length > 0)))))},
          ssh: {passwords: $pw, root: $root, failed: $fails, failed_ips: $ips}}'
}

wb_t_alerts() {
    local f first _l active rules k
    alerts_load
    active=$(for f in "$AL_STATE"/active/*; do
                 [[ -f $f ]] || continue
                 read -r first _l <"$f"; printf '%s\t%s\t%s\n' "${f##*/}" "$first" "$(sed -n 2p "$f" | tr '\t' ' ')"
             done | wb_mask | _wb_rows key since:n text)
    rules=$(for k in "${AL_KEYS[@]}"; do [[ $k == A_* ]] && printf '%s\t%s\n' "${k#A_}" "${!k}"; done | _wb_rows key on:b)
    jq -n --argjson enabled "$(_wb_01 alerts_enabled)" --argjson telegram "$([[ -f $TG_CONF ]] && echo true || echo false)" \
        --argjson last_run "$(grep -Ex '[0-9]+' "$AL_STATE/last_run" 2>/dev/null || echo null)" \
        --argjson active "$active" --argjson rules "$rules" --argjson disk_pct "$DISK_PCT" --argjson ram_free_pct "$RAM_FREE_PCT" \
        --arg load_per_core "$LOAD_PER_CORE" --argjson swap_pct "$SWAP_PCT" --argjson sshfail_count "$SSHFAIL_COUNT" \
        --argjson repeat_hours "$REPEAT_HOURS" --argjson forecast_days "$FORECAST_DAYS" --arg daily_report "$DAILY_REPORT" \
        --arg restore_test "$RESTORE_TEST" --arg restore_last "$(rt_last)" '$ARGS.named'
}

# _wb_last <file>  - "<date> <time> <RESULT> <text>" -> {last_at, last_result, last_text}
_wb_last() {
    local d="" t="" r="" x=""; [[ -f $1 ]] && read -r d t r x <"$1"
    jq -n --arg last_at "${d:+$d $t}" --arg last_result "$r" --arg last_text "$x" '$ARGS.named'
}
# _wb_files <folder>  - names on stdin -> name, bytes
_wb_files() { local f; while IFS= read -r f; do [[ -n $f ]] && printf '%s\t%s\n' "$f" "$(stat -c %s "$1/$f" 2>/dev/null)"; done | _wb_rows name bytes:n; }

wb_t_backups() {
    db_load; sb_load
    jq -n --argjson db_on "$(_wb_01 db_installed)" --argjson drive "$(_wb_01 db_drive_ready)" --argjson key "$(_wb_01 sb_key_have)" \
        --argjson dl "$(_wb_last "$STATE_DIR/db-last-backup")" --argjson sl "$(_wb_last "$STATE_DIR/server-last-backup")" \
        --arg ds "$DB_SCHEDULE" --arg ss "$SB_SCHEDULE" \
        --argjson dk "[$DB_KEEP_LOCAL,$DB_KEEP_DRIVE]" --argjson sk "[$SB_KEEP_LOCAL,$SB_KEEP_DRIVE]" \
        --slurpfile df <(db_local_backups | head -n 100 | _wb_files "$DB_BACKUP_DIR") --slurpfile sf <(sb_local_list | head -n 100 | _wb_files "$SB_DIR") \
        '{drive: $drive,
          db: ($dl + {installed: $db_on, schedule: $ds, keep_local: $dk[0], keep_drive: $dk[1], files: $df[0]}),
          server: ($sl + {key: $key, schedule: $ss, keep_local: $sk[0], keep_drive: $sk[1], files: $sf[0]})}'
}

# _wb_drive <folder> <name pattern>  - name and size of the backups there, newest name first
_wb_drive() {
    db_rclone lsf --format ps --separator '|' --files-only "gdrive:$1" 2>/dev/null |
        awk -F'|' -v re="$2" '$1 ~ re {print $1 "\t" $2}' |
        sed -E 's/^(.*)([0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{4})/\2 \1\2/' | sort -r | cut -d' ' -f2- | head -n 100 | _wb_rows name bytes:n
}
wb_t_drive() {
    db_load
    local on db='[]' sv='[]' reach=false; on=$(_wb_01 db_drive_ready)
    if [[ $on == true ]] && timeout 15 rclone --config "$DB_RCLONE_CONF" lsd gdrive: >/dev/null 2>&1; then
        reach=true
        db=$(_wb_drive "$DB_DRIVE_DIR" '[.]dump$'); sv=$(_wb_drive "$(sb_drive_dir)" '[.]gpg$')
    fi
    jq -n --argjson connected "$on" --argjson reachable "$reach" --argjson db "${db:-[]}" --argjson server "${sv:-[]}" '$ARGS.named'
}

wb_t_updates() {
    local rows; rows=$(pending_updates_table | _wb_rows name current new kind)
    jq -n --slurpfile items <(echo "${rows:-[]}") --argjson auto "$(_wb_01 autoupd_enabled)" --argjson reboot "$(_wb_01 reboot_needed)" \
        --arg version "$VERSION" --arg latest "$(SU_TIMEOUT=5 cached release 3600 selfupdate_latest_version)" --arg manager "$(pkg_mgr)" \
        '$ARGS.named | .items = (.items[0] | map({name, current, new, security: (.kind == "security")}) | sort_by(.security | not))
         | .pending = (.items | length) | .security = ([.items[] | select(.security)] | length)'
}

wb_t_logs() { wb_log_ids | _wb_rows id group title; }
