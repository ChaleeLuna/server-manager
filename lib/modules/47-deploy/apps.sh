# shellcheck shell=bash
# =============================================================================
#  47-deploy/apps.sh - add, edit and remove apps; the app's .env; database link
# =============================================================================

# _dp_ask <title> <text> <default> <check-function> <why>  - asks until the answer
# passes the check; 1 on Cancel or an empty answer
_dp_ask() {
    local a
    while :; do
        a=$(ui_input "$1" "$2" "$3") || return 1
        [[ -n $a ]] || return 1
        if "$4" "$a"; then printf '%s' "$a"; return 0; fi
        ui_msg "$1" "$5"
    done
}

_dp_new_name() {
    dp_valid_app "$1" || return 1
    [[ ! -e $(dp_app_dir "$1")/app.conf ]] || { ui_msg "Add app" "An app named $1 already exists."; return 1; }
}

# _dp_host_free <host>  - valid, in a domain of the token, not used by another app
_dp_host_free() {
    local h=$1 a
    dp_valid_host "$h" || { ui_msg "Hostname" "Use a full name in small letters, e.g. shop.example.com"; return 1; }
    local rc; dp_cf_zone_for "$h" >/dev/null; rc=$?
    (( rc == 1 )) && { ui_msg "Hostname" "$h is not in a domain your Cloudflare token can see."; return 1; }
    (( rc == 0 )) || { ui_msg "Hostname" "Could not ask Cloudflare: $DP_CF_ERROR"; return 1; }
    if printf '%s\n' "${APP_SITES[@]}" | cut -d'|' -f4 | grep -qxF "$h"; then
        ui_msg "Hostname" "$h is already used by another frontend of $APP_NAME."; return 1
    fi
    for a in $(dp_list_apps); do
        [[ $a == "$APP_NAME" ]] && continue
        if ( dp_app_load "$a"; dp_site_list | cut -d'|' -f4 | grep -qxF "$h" ); then
            ui_msg "Hostname" "$h is already used by $a."; return 1
        fi
    done
}

# _dp_ask_mode  - sets APP_MODE (+ APP_HOST / APP_TS_PORT); 1 = cancelled
_dp_ask_mode() {
    local m
    m=$(ui_menu "Mode" "How should people reach ${DP_ASK_NAME:-$APP_NAME}?" \
        public  "public - on the internet through Cloudflare Tunnel" \
        private "private - only in your tailnet through Tailscale" \
        none    "none - runs, reachable only on this server") || return 1
    case $m in
        public)
            if dp_cf_ready; then APP_HOST=$(_dp_ask_host) || return 1
            else
                APP_HOST=""
                ui_msg "Mode" "Cloudflare is not connected yet, so there is no hostname for now.
Until you have a domain, use: Deploy > Cloudflare > Quick test link
(a temporary trycloudflare.com address)."
            fi
            APP_TS_PORT="" ;;
        private)
            dp_ts_installed || { ui_msg "Mode" "Tailscale is not installed. Use: Deploy > Tailscale > Install."; return 1; }
            APP_HOST=""
            [[ -n $APP_TS_PORT ]] || APP_TS_PORT=$(dp_free_port 8443) ;;
        none) APP_HOST="" APP_TS_PORT="" ;;
        *) return 1 ;;
    esac
    APP_MODE=$m
}

# _dp_ask_modes  - _dp_ask_mode for every frontend of the loaded app; 1 = cancelled
_dp_ask_modes() {
    local s line
    (( ${#APP_SITES[@]} )) || { _dp_ask_mode; return; }
    for s in $(dp_site_list | cut -d'|' -f1); do line=$(_dp_ask_site "$s") && dp_site_set "$line" || return 1; done
}

# _dp_ask_site <service>  - asks the mode of one frontend, prints its new line
_dp_ask_site() (
    main=$APP_SERVICE
    dp_site_use "$1" || exit 1
    (( ${#APP_SITES[@]} == 0 )) || DP_ASK_NAME="$APP_NAME - $1"
    [[ $1 == "$main" ]] || DP_ASK_HOST="$1-$APP_NAME"
    _dp_ask_mode && dp_site_list | head -n1
)

# _dp_local_ports  - a free port on 127.0.0.1 for each frontend that has none
_dp_local_ports() {
    local l
    APP_LOCAL_PORT=$(dp_free_port 18000)
    for l in "${APP_SITES[@]}"; do
        [[ $(cut -d'|' -f6 <<<"$l") ]] || dp_site_set "$(awk -F'|' -v OFS='|' -v p="$(dp_free_port 18000)" '{$6 = p; print}' <<<"$l")"
    done
}

# dp_template_fill <template repo>  - the settings every repo made from it starts with
dp_template_fill() {
    APP_SERVICE=frontend APP_PORT=8080 APP_HEALTH_PATH=/api/health APP_SITES=()
    if [[ $1 == */web-app-template-multi ]]; then APP_SERVICE=web APP_SITES=("admin|8080|none||||/api/health"); fi
}

# _dp_link_db  - database + user for the loaded app, DATABASE_URL into its .env
_dp_link_db() {
    local n p env
    n=$(dp_db_name "$APP_NAME")
    db_valid_name "$n" || { ui_msg "Database" "$n cannot be a database name."; return 1; }
    db_need_running || return 1
    p=$(db_create_user "$n" "$n") || return 1
    [[ -n $p ]] || return 1
    env="$(dp_app_dir "$APP_NAME")/.env"
    mkdir -p "$(dirname "$env")"
    ( umask 077; touch "$env"; sed -i '/^DATABASE_URL=/d' "$env"
      printf 'DATABASE_URL=postgresql://%s:%s@%s:5432/%s\n' "$n" "$p" "$DB_CT" "$n" >>"$env" )
    chmod 600 "$env"
    APP_DB=$n
}

_dp_show_workflow() {
    { echo "Save this file in $APP_REPO as .github/workflows/deploy.yml, then push to $APP_BRANCH:"
      echo; dp_workflow_text "$APP_NAME"; } | ui_text "Workflow for $APP_NAME"
}

_dp_runner_setup() {
    local tok=""
    if [[ -n ${DP_GH_TOKEN:-} ]]; then                       # Add app has the GitHub token already
        if dp_gh_runner_token "$APP_REPO"; then tok=$DP_GH_REG
        else ui_msg "GitHub runner" "GitHub gave no runner token: $DP_GH_ERROR
You can paste one in the next box."; fi
    fi
    [[ -n $tok ]] || tok=$(ui_password "GitHub runner" "Registration token for $APP_REPO:
GitHub: the repo / Settings / Actions / Runners / New self-hosted runner,
copy the token after --token (valid 1 hour). Leave empty to do it later.") || tok=""
    if [[ -z $tok ]]; then
        ui_msg "GitHub runner" "Skipped. You can install the runner later from the Runner item of $APP_NAME (Apps)."
        return 1
    fi
    ui_info "GitHub runner" "Installing the runner for $APP_REPO..."
    if dp_runner_install "$APP_NAME" "$tok"; then ui_msg "GitHub runner" "The runner for $APP_REPO is installed and running."; return 0; fi
    ui_msg "GitHub runner" "Runner not installed: $DP_REASON"
    return 1
}

# _dp_docker_ok  - Docker ready and new enough for Deploy, or says what to do
_dp_docker_ok() {
    docker_need "Add app" "Deploy > Apps > Add app" || return 1
    dp_compose_version_ok || { ui_msg "Add app" "$DP_REASON: Updates"; return 1; }
}

# the GitHub token lives in these functions' local variable and ends with them
dp_add_app()           { local DP_GH_TOKEN="" DP_GH_REG=""; _dp_add_app; }
dp_add_from_template() { local DP_GH_TOKEN="" DP_GH_REG=""; _dp_add_from_template; }

_dp_add_app() {
    local t="Add app" tmp def DP_ITEMS=() DP_SRC="" DP_GH_REPOS="" DP_GH_BRANCHES="" DP_GH_FILES=""
    _dp_docker_ok || return 1
    dp_app_defaults
    _dp_gh_open "$t" "repo, branch and service" dp_gh_repos || return 1
    _dp_repo_items
    APP_REPO=$(_dp_choose "$t" "GitHub repo (private), as owner/name" "" dp_valid_repo "Write it as owner/name, e.g. me/shop." "${DP_ITEMS[@]}") || return 1
    def=${APP_REPO#*/}; def=${def,,}; def=${def//[._]/-}; dp_valid_app "$def" || def=""
    APP_NAME=$(_dp_ask "$t" "Short name for the app (small letters, digits, -), e.g. shop" "$def" _dp_new_name \
        "Use small letters, digits and -, starting with a letter (at most 31).") || return 1

    DP_ITEMS=() def=main
    if [[ -n $DP_GH_TOKEN ]]; then
        ui_info "$t" "Asking GitHub..."
        if dp_gh_branches "$APP_REPO"; then
            _dp_line_items "$DP_GH_BRANCHES" "default branch" dp_valid_branch; def=${DP_ITEMS[0]:-main}
        else _dp_gh_list_failed "$t" "The branch"; fi
    fi
    APP_BRANCH=$(_dp_choose "$t" "Branch to deploy" "$def" dp_valid_branch "Not a branch name." "${DP_ITEMS[@]}") || return 1

    DP_ITEMS=() def=docker-compose.prod.yml
    if [[ -n $DP_GH_TOKEN ]]; then
        ui_info "$t" "Asking GitHub..."
        if dp_gh_compose_files "$APP_REPO" "$APP_BRANCH"; then
            _dp_line_items "$DP_GH_FILES" "" _dp_valid_compose; def=${DP_ITEMS[0]:-$def}
        else _dp_gh_list_failed "$t" "The compose file"; fi
    fi
    APP_COMPOSE=$(_dp_choose "$t" "Compose file in the repo" "$def" _dp_valid_compose "Use a file name inside the repo." "${DP_ITEMS[@]}") || return 1

    tmp=""
    if [[ -n $DP_GH_TOKEN ]] && tmp=$(mktemp -d); then
        ui_info "$t" "Asking GitHub..."
        dp_gh_file "$APP_REPO" "$APP_BRANCH" "$APP_COMPOSE" "$tmp" || _dp_gh_list_failed "$t" "The service"
    fi
    _dp_ask_service "$t" "$tmp" gh; def=$?
    [[ -z $tmp ]] || rm -rf -- "$tmp"
    (( def == 0 )) || return 1
    _dp_add_finish || return 1
    _dp_show_workflow
    return 0
}

# _dp_add_finish  - the questions every new app gets (mode, database, runner); saves it
_dp_add_finish() {
    _dp_ask_modes || return 1
    _dp_local_ports
    if ui_yesno "Database" "Create a PostgreSQL database and user for $APP_NAME?
DATABASE_URL is then put in the app's .env."; then
        _dp_link_db || { ui_msg "Database" "No database was made, so the app was not added."; return 1; }
    fi
    dp_app_save
    log "deploy: app $APP_NAME added ($APP_REPO, $APP_MODE)"
    _dp_runner_setup
    dp_notify ok "App added: $APP_NAME"
    return 0
}

_dp_template_repo() { dp_valid_repo "$1" && _dp_new_name "${1#*/}"; }

# _dp_add_from_template  - a repo made from repository-template: only the repo is asked,
# its name is the app's name (the template's workflow uses it too)
_dp_add_from_template() {
    local t="Add app" text from DP_ITEMS=() DP_GH_REPOS=""
    _dp_docker_ok || return 1
    dp_app_defaults
    _dp_gh_open "$t" "the repo" dp_gh_repos || return 1
    _dp_repo_items template
    if [[ -n $DP_GH_TOKEN ]] && (( ${#DP_ITEMS[@]} == 0 )); then
        ui_msg "$t" "This token sees no repo made from the templates, so all its repos are listed."
        _dp_repo_items
    fi
    APP_REPO=$(_dp_choose "$t" "GitHub repo made from the template, as owner/name" "" _dp_template_repo \
        "Write it as owner/name, e.g. me/shop. The repo's name becomes the app's name:
small letters, digits and -, starting with a letter (at most 31)." "${DP_ITEMS[@]}") || return 1
    APP_NAME=${APP_REPO#*/}
    from=$(awk -F'\t' -v r="$APP_REPO" '$1 == r {print $4; exit}' <<<"$DP_GH_REPOS")
    _dp_from_our_template "$from" || from=$(_dp_pick_template "$t" "Which template was $APP_REPO made from?") || return 1
    dp_template_fill "$from"
    _dp_add_finish || return 1
    text="$APP_NAME is ready. The repo already holds its workflow.
With the runner installed, a push to $APP_BRANCH deploys it (a push already
waiting on GitHub starts by itself)."
    [[ $(dp_base_dir) == "$DP_TEMPLATE_DIR" ]] || text+="

This tool is not in $DP_TEMPLATE_DIR, so add a variable to the repo first:
Settings / Secrets and variables / Actions / Variables / New repository variable
  SERVER_MANAGER_DIR = $(dp_base_dir)"
    ui_msg "$t" "$text"
}

_dp_valid_compose() { [[ $1 =~ ^[A-Za-z0-9._/-]+$ && $1 != *..* && $1 != /* ]]; }

dp_edit_env() {
    local f ed
    dp_app_load "$1" || return 1
    f="$(dp_app_dir "$1")/.env"
    ( umask 077; touch "$f" ); chmod 600 "$f"
    ed=${EDITOR_CMD:-}
    [[ -n $ed ]] || { command -v nano >/dev/null 2>&1 && ed=nano || ed=vi; }
    run_visible "Edit .env of $1 (saved on this server only)" "$ed" "$f"
    chmod 600 "$f"
    log "deploy: edited .env of $1"
}

_dp_after_change() { ui_yesno "Deploy" "Deploy $APP_NAME now?" && run_visible "Deploy $APP_NAME" dp_deploy "$APP_NAME"; }

# _dp_edit_branch  - prints the new branch of the loaded app
_dp_edit_branch() {
    local DP_GH_TOKEN="" DP_GH_BRANCHES="" DP_ITEMS=()
    _dp_gh_open "Branch" "the branch" dp_gh_branches "$APP_REPO" || return 1
    [[ -n $DP_GH_TOKEN ]] && _dp_line_items "$DP_GH_BRANCHES" "default branch" dp_valid_branch
    _dp_choose "Branch" "Branch to deploy" "$APP_BRANCH" dp_valid_branch "Not a branch name." "${DP_ITEMS[@]}"
}

dp_edit_app() {
    local app=$1 c v om oh ot labelled DP_ITEMS=() DP_SRC=""
    while :; do
        dp_app_load "$app" || return 1
        labelled=""; dp_labelled && labelled=1
        v="   $APP_MODE   $(dp_url)"; (( ${#APP_SITES[@]} == 0 )) || v=$'\n'"$(dp_urls)"
        c=$(UI_NOTAGS=1 ui_menu "App: $app" "$APP_REPO ($APP_BRANCH)$v
runner: $(dp_runner_state "$app")" \
            branch   "Branch - now: $APP_BRANCH" \
            service  "Service and port - now: $APP_SERVICE:$APP_PORT" \
            mode     "Mode and hostname - public, private or none" \
            health   "Health path - now: $APP_HEALTH_PATH" \
            env      "Edit .env - app settings and secrets, kept on this server" \
            db       "Database - ${APP_DB:-none}; make one and add DATABASE_URL" \
            limits   "CPU and RAM limits - how much each service may use" \
            runner   "Runner - install, reinstall or remove the runner" \
            workflow "Show workflow - the file to put in the repo") || return 0
        if [[ -n $labelled && ( $c == service || $c == health ) ]]; then
            ui_msg "App: $app" "The repo decides this: $APP_COMPOSE gives each frontend a label with
its port and health path, e.g. server-manager.frontend: \"8080/api/health\".
Change it there and push."
            continue
        fi
        case $c in
            branch)
                v=$(_dp_edit_branch) || continue
                dp_app_edit dp_app_set APP_BRANCH "$v"; _dp_after_change ;;
            service)
                v=$(dp_current); DP_ITEMS=() DP_SRC=""
                _dp_ask_service "Service" "${v:+$(dp_rel_dir)/$v}" || continue
                dp_app_edit dp_app_set APP_SERVICE "$APP_SERVICE" APP_PORT "$APP_PORT"
                dp_online || ui_msg "Online" "Could not update the address: $DP_REASON"
                _dp_after_change ;;
            mode)
                if [[ -n $labelled ]]; then
                    v=$(_dp_pick_site "Mode and hostname") && v=$(_dp_ask_site "$v") || continue
                    IFS='|' read -r v _ om oh ot _ <<<"$v"
                    run_visible "Changing $v of $app to $om" dp_site_change_mode "$app" "$v" "$om" "$oh" "$ot" ||
                        ui_msg "Online" "$DP_REASON"
                    continue
                fi
                om=$APP_MODE oh=$APP_HOST ot=$APP_TS_PORT
                _dp_ask_mode || continue
                dp_app_edit dp_app_set APP_MODE "$APP_MODE" APP_HOST "$APP_HOST" APP_TS_PORT "$APP_TS_PORT"
                dp_offline "$om" "$oh" "$ot" || ui_msg "Online" "The old address was not fully removed: $DP_REASON"
                dp_app_load "$app"
                dp_online || ui_msg "Online" "Could not put $app online: $DP_REASON"
                log "deploy: $app mode $om -> $APP_MODE"
                _dp_after_change ;;
            health)
                v=$(_dp_choose "Health path" "Path the health check opens, e.g. / or /health" "$APP_HEALTH_PATH" dp_valid_path "Start with / and use plain URL characters." \
                    / "the start page" /health "" /healthz "" /api/health "used by the templates") || continue
                dp_app_edit dp_app_set APP_HEALTH_PATH "$v" ;;
            env)      dp_env_menu "$app" ;;
            limits)   dp_limits_menu "$app" ;;
            db)
                if [[ -n $APP_DB ]]; then ui_msg "Database" "$app already uses database $APP_DB."; continue; fi
                _dp_link_db && dp_app_edit dp_app_set APP_DB "$APP_DB" && _dp_after_change ;;
            runner)
                v=$(UI_NOTAGS=1 ui_menu "Runner" "Runner for $APP_REPO: $(dp_runner_state "$app")" \
                    install "Install - paste a new registration token" \
                    remove  "Remove - stop and delete this app's runner") || continue
                if [[ $v == install ]]; then _dp_runner_setup
                else
                    v=$(ui_password "Remove runner" "Removal token (repo / Settings / Actions / Runners / the runner / Remove).
Leave empty to remove it here only; then delete the offline runner on GitHub.") || v=""
                    dp_runner_remove "$app" "$v"
                fi ;;
            workflow) _dp_show_workflow ;;
        esac
    done
}

dp_remove_app() {
    local app=$1 cur vols="" s mode host ts db sites=() addr
    dp_app_load "$app" || return 1
    addr="Its address ($(dp_url)) stops working."
    (( ${#APP_SITES[@]} == 0 )) || addr="These addresses stop working:"$'\n'"$(dp_urls)"
    ui_yesno "Remove app" "Remove $app? Its containers, releases, runner and settings are deleted.
$addr" || return 1
    mapfile -t sites < <(dp_site_list); db=$APP_DB
    cur=$(dp_current)
    if [[ -n $cur ]]; then
        ui_yesno "Remove app" "Also delete the app's Docker volumes (its stored data)?" && vols=-v
        dp_compose "$(dp_rel_dir)/$cur" down $vols >/dev/null 2>&1
    fi
    dp_quick_stop_all "$app"
    dp_runner_remove "$app"
    rm -rf -- "${DP_APPS_DIR:?}/${app:?}" "${DP_SRV:?}/${app:?}" "${DP_ERRORS:?}/${app:?}"
    for s in "${sites[@]}"; do
        IFS='|' read -r _ _ mode host ts _ <<<"$s"
        dp_offline "$mode" "$host" "$ts" || ui_msg "Remove app" "Some parts are left in Cloudflare: DNS record $host and its route.
Remove them in the Cloudflare dashboard. ($DP_REASON)"
    done
    if [[ -n $db ]] && ui_yesno "Remove app" "Also delete database $db and its user?
Back it up first: Database > Backup now. The default is to keep it."; then
        db_drop_db "$db"; db_drop_user "$db"
    fi
    log "deploy: app $app removed"
    APP_NAME=$app dp_notify ok "App removed: $app"
}
