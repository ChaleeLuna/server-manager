# shellcheck shell=bash
# =============================================================================
#  47-deploy/create.sh - Create app: a new GitHub repo from a template, its database,
#  runner, first deploy and address, in one go. Can be continued after a failure.
# =============================================================================

_dp_poll_sleep() { if (( DP_POLL )); then sleep "$1"; else sleep 0.05; fi; }

_dp_was_deployed() { [[ -L $DP_SRV/$1/current ]]; }

# a new name, or an app whose first deploy never worked
_dp_create_name() {
    dp_valid_app "$1" || return 1
    if [[ -e $(dp_app_dir "$1")/app.conf ]] && _dp_was_deployed "$1"; then
        ui_msg "Create app" "An app named $1 already exists and was deployed."; return 1
    fi
}

_dp_from_our_template() { local t; for t in "${DP_TEMPLATES[@]}"; do t=${t#*|}; [[ ${t%%|*} == "$1" ]] && return 0; done; return 1; }

# _dp_pick_template <title> <question>  - prints owner/name of the chosen template
_dp_pick_template() {
    local t k items=() c
    for t in "${DP_TEMPLATES[@]}"; do items+=("${t%%|*}" "${t##*|}"); done
    c=$(UI_NOTAGS=1 ui_menu "$1" "$2" "${items[@]}") || return 1
    for t in "${DP_TEMPLATES[@]}"; do k=${t%%|*}; t=${t#*|}; [[ $k == "$c" ]] && { echo "${t%%|*}"; return 0; }; done
    return 1
}

_dp_create_token_text() {
    cat <<EOT
GitHub token (used now, never saved). Make it once and keep it in your
password manager: GitHub / Settings / Developer settings /
Fine-grained tokens. Repository access: All repositories. Permissions:
  Administration: Read and write     Contents: Read-only
  Actions: Read and write$([[ $(dp_base_dir) == "$DP_TEMPLATE_DIR" ]] || printf '            Variables: Read and write')
EOT
}

# dp_create_app  - the token lives in this function's local variable and ends with it
dp_create_app() { local DP_GH_TOKEN="" DP_GH_REG=""; _dp_create_app; }

_dp_create_app() {
    local t="Create app" new="" template="" want_db="" rc url text addr s
    _dp_docker_ok || return 1
    dp_need_jq || { ui_msg "$t" "jq could not be installed."; return 1; }
    dp_app_defaults
    APP_NAME=$(_dp_ask "$t" "Name for the app and its GitHub repo (small letters, digits, -), e.g. shop" "" _dp_create_name \
        "Use small letters, digits and -, starting with a letter (at most 31).") || return 1
    if [[ -e $(dp_app_dir "$APP_NAME")/app.conf ]]; then
        dp_app_load "$APP_NAME"
        ui_yesno "$t" "$APP_NAME ($APP_REPO) was added but never deployed. Continue with it?" || return 1
    else new=1; fi

    DP_GH_TOKEN=$(ui_password "$t" "$(_dp_create_token_text)") || return 1
    [[ $DP_GH_TOKEN =~ ^[A-Za-z0-9_]+$ ]] || { ui_msg "$t" "That does not look like a GitHub token."; return 1; }
    ui_info "$t" "Asking GitHub..."
    dp_gh_login || { ui_msg "$t" "$DP_GH_ERROR"; return 1; }
    [[ -n $new ]] && APP_REPO="$DP_GH_LOGIN/$APP_NAME"
    dp_gh_repo "$APP_REPO"; rc=$?
    case $rc in
        0)  if ! _dp_from_our_template "$DP_GH_FROM"; then
                ui_msg "$t" "The repo $APP_REPO already exists and was not made from a template of this tool.
Pick another name, or use: Apps > Add app."; return 1
            fi
            if [[ -n $new ]]; then ui_yesno "$t" "The repo $APP_REPO already exists (made from $DP_GH_FROM). Use it?" || return 1; fi ;;
        1)  template=$(_dp_pick_template "$t" "What should $APP_NAME start from?") || return 1
            dp_gh_template_ok "$template" || { ui_msg "$t" "$DP_GH_ERROR"; return 1; } ;;
        *)  ui_msg "$t" "$DP_GH_ERROR"; return 1 ;;
    esac

    if [[ -n $new ]]; then
        dp_template_fill "${template:-$DP_GH_FROM}"
        _dp_ask_modes || return 1
        if dp_site_list | cut -d'|' -f3 | grep -qx private && ! dp_ts_dnsname >/dev/null; then
            ui_msg "$t" "This server is not in a tailnet yet. Use: Deploy > Tailscale > Log in."; return 1
        fi
        _dp_local_ports
        addr="Address:     $(dp_url)"; (( ${#APP_SITES[@]} == 0 )) || addr=$(dp_urls)
        if ui_yesno "Database" "Create a PostgreSQL database and user for $APP_NAME?"; then
            want_db=1; db_need_running || return 1
        fi
        ui_yesno "$t" "Create it now?
GitHub repo: $APP_REPO (private)${template:+, from $template}
$addr
Database:    $([[ -n $want_db ]] && dp_db_name "$APP_NAME" || echo none)" || return 1
        if [[ -n $want_db ]] && ! _dp_link_db; then ui_msg "$t" "No database was made, so nothing was created."; return 1; fi
        dp_app_save
        log "deploy: app $APP_NAME added ($APP_REPO, $APP_MODE)"
    fi

    if ! run_visible "Create $APP_NAME" _dp_create_run "$template"; then
        text="After fixing it, use Create app with the same name: it continues where it stopped."
        _dp_was_deployed "$APP_NAME" && text="It is deployed. After fixing it, use: Deploy > Deploy again."
        ui_msg "$t" "$APP_NAME is not finished: $DP_REASON

Nothing was deleted. $text"
        return 1
    fi
    dp_notify ok "App created: $APP_NAME$(dp_urls_text)"
    text="$APP_NAME is online: $(dp_url)"
    (( ${#APP_SITES[@]} == 0 )) || text="$APP_NAME is online:$(dp_urls_text)"
    [[ -n $DP_CREATE_NOTE ]] && text+=$'\n'"$DP_CREATE_NOTE"
    ui_msg "$t" "$text

Work on it on your computer:
  git clone https://github.com/$APP_REPO.git
A push to $APP_BRANCH deploys it. README.md and AGENTS.md in the repo say how."
    s=$(dp_site_list | awk -F'|' '$3 == "public" && $4 == "" {print $1; exit}')
    if [[ -n $s ]] &&
       ui_yesno "Quick test link" "$APP_NAME$( [[ $s == "$APP_SERVICE" ]] || echo " - $s") has no domain yet. Open a temporary test link now?"; then
        if url=$(dp_quick_start "$APP_NAME" "$s"); then ui_msg "Quick test link" "$url
For testing only - the address changes every time it starts."
        else ui_msg "Quick test link" "No address came back. Try: Deploy > Cloudflare > Quick test link."; fi
    fi
    return 0
}

# _dp_create_run [template]  - the steps; 1 + DP_REASON (also printed) where it stopped
_dp_create_run() {
    _dp_create_steps "$@" && return 0
    echo "STOPPED: $DP_REASON"
    return 1
}

# _dp_create_steps [template]  - template empty = the repo is there already; every step can
# be run again
_dp_create_steps() {
    local template=${1:-} had what
    DP_REASON="" DP_CREATE_NOTE=""
    if [[ -n $template ]]; then
        echo "==> Making the GitHub repo $APP_REPO from $template"
        dp_gh_create "$template" "$APP_REPO" || { DP_REASON="GitHub repo: $DP_GH_ERROR"; return 1; }
    fi
    echo "==> Turning on Dependabot alerts and security updates"
    for what in vulnerability-alerts automated-security-fixes; do
        dp_gh_api PUT "/repos/$APP_REPO/$what" ||
            { echo "    not turned on: $DP_GH_ERROR"; DP_CREATE_NOTE="Turn on Dependabot in the repo: Settings / Advanced Security."; }
    done
    if [[ $(dp_base_dir) != "$DP_TEMPLATE_DIR" ]]; then
        if ! dp_gh_api POST "/repos/$APP_REPO/actions/variables" \
            "$(jq -nc --arg v "$(dp_base_dir)" '{name: "SERVER_MANAGER_DIR", value: $v}')" &&
           [[ $DP_GH_CODE != 409 ]]; then                  # 409 = made by an earlier try
            DP_REASON="repo variable SERVER_MANAGER_DIR: $DP_GH_ERROR"; return 1
        fi
        # before the runner is there to take it: that run looks for the tool in the default folder
        dp_gh_cancel_waiting "$APP_REPO" || { DP_REASON="first deploy: $DP_GH_ERROR"; return 1; }
    fi
    had=$(_dp_history_count)
    if [[ $(dp_runner_state "$APP_NAME") != running ]]; then
        echo "==> Installing the GitHub runner"
        dp_gh_runner_token "$APP_REPO" || { DP_REASON="runner: $DP_GH_ERROR"; return 1; }
        dp_runner_install "$APP_NAME" "$DP_GH_REG" || { DP_REASON="runner: $DP_REASON"; return 1; }
    fi
    if (( $(_dp_history_count) == had )); then              # not deployed meanwhile
        dp_gh_start_deploy "$APP_REPO" || { DP_REASON="first deploy: $DP_GH_ERROR"; return 1; }
    fi
    echo "==> Waiting for the first deploy (the first build takes a few minutes)"
    _dp_wait_first_deploy "$had" || return 1
    echo "==> Checking the address"
    dp_reachable || DP_CREATE_NOTE+="${DP_CREATE_NOTE:+$'\n'}The address does not answer yet; a new name can take some minutes."
    return 0
}

_dp_history_count() { awk -F'\t' -v a="$APP_NAME" '$2 == a {n++} END {print n + 0}' "$DP_HISTORY" 2>/dev/null || echo 0; }

# _dp_wait_first_deploy <history lines before>  - shows the deploy's output while the runner
# works; 1 + DP_REASON when it failed, or when the GitHub job ended without a deploy
_dp_wait_first_deploy() {
    local had=$1 log="$STATE_DIR/deploy-$APP_NAME.log" seen=0 n i=0 end last
    end=$(( SECONDS + DP_BUILD_TIMEOUT + DP_WAIT + 600 ))
    [[ $had == 0 ]] || seen=$(wc -l <"$log" 2>/dev/null || echo 0)
    while :; do
        n=$(wc -l 2>/dev/null <"$log" || echo 0)
        (( n < seen )) && seen=0                             # a new deploy started the file again
        if (( n > seen )); then sed -n "$(( seen + 1 )),${n}p" "$log" | sed 's/^/    /'; seen=$n; fi
        (( $(_dp_history_count) > had )) && break
        if (( i % 5 == 4 )) && dp_gh_last_run "$APP_REPO" && [[ $DP_GH_RUN == completed* ]]; then
            _dp_poll_sleep 3
            (( $(_dp_history_count) > had )) && break
            DP_REASON="the GitHub job ended (${DP_GH_RUN#completed }) before the deploy started"; return 1
        fi
        (( SECONDS < end )) || { DP_REASON="no deploy after $(( (DP_BUILD_TIMEOUT + DP_WAIT + 600) / 60 )) minutes - see the Actions page of $APP_REPO"; return 1; }
        i=$(( i + 1 )); _dp_poll_sleep 3
    done
    # the result is noted before the app goes online: wait until the deploy lets go of its lock
    ( flock -w 120 9 ) 9>>"$STATE_DIR/deploy-$APP_NAME.lock"
    sed -n "$(( seen + 1 )),\$p" "$log" 2>/dev/null | sed 's/^/    /'
    last=$(awk -F'\t' -v a="$APP_NAME" '$2 == a {r = $4 "\t" $5} END {print r}' "$DP_HISTORY")
    if [[ ${last%%$'\t'*} != OK ]]; then DP_REASON="first deploy: ${last#*$'\t'} (Deploy > Logs > Last deploy output)"; return 1; fi
    last=$(sed -n 's/^==> Running, but going online FAILED: //p' "$log" 2>/dev/null | tail -n1)
    [[ -z $last ]] || { DP_REASON="it runs, but going online failed: $last"; return 1; }
}

# dp_reachable  - every frontend of the loaded app answers at its address
dp_reachable() {
    local s
    for s in $(dp_site_list | cut -d'|' -f1); do ( dp_site_use "$s"; _dp_reachable_one ) || return 1; done
}

# _dp_reachable_one  - up to 30 s; 0 when it has no address
_dp_reachable_one() {
    local i u; u=$(dp_url)
    [[ $u == https://* ]] || return 0
    for (( i = 0; i < 10; i++ )); do
        curl -fsS -o /dev/null -m 5 "$u$APP_HEALTH_PATH" 2>/dev/null && return 0
        _dp_poll_sleep 3
    done
    return 1
}
