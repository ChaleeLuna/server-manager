# shellcheck shell=bash
# =============================================================================
#  47-deploy/deploy.sh - one deploy: checkout -> release -> build -> start ->
#  health -> online, or roll back; Telegram + history; one at a time per app
# =============================================================================

# dp_notify ok|warn|fail <text>  - Telegram (like the Database menu), .env values hidden
dp_notify() { db_notify "$1" "$(printf '%s' "$2" | dp_mask "$APP_NAME")"; }

# _dp_excerpt [lines]  - stdin made fit for Telegram: secrets hidden before anything is cut,
# repeated lines once, the newest [15] lines, at most 200 characters each and 3000 in all
# (counted as HTML: Telegram refuses a message that was cut inside &lt;)
_dp_excerpt() {
    dp_mask "$APP_NAME" | tr -d '\r' | sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' | grep -v '^[[:space:]]*$' | uniq |
        tail -n "${1:-15}" | awk '{ l = substr($0, 1, 200); h = l; n += length(l) + 1 + 4 * gsub(/[&<>]/, "", h)
            if (n > 3000) exit; print l }' | iconv -c -f UTF-8 -t UTF-8 2>/dev/null
    return 0
}

# _dp_build_error <file>  - what failed in a build's output: Docker repeats it after a line of
# dashes; without one the last lines
_dp_build_error() {
    if grep -q '^------$' "$1"; then sed -n '/^------$/,$p' "$1" | grep -vE '^-+$' | head -n 25 | _dp_excerpt 25
    else _dp_excerpt <"$1"; fi
}

# _dp_notify_fail <text> [error lines]
_dp_notify_fail() {
    dp_notify fail "$1${2:+$'\n\n'$2}"$'\n\n'"Full log: Deploy > Logs > Failed deploys"
    tg_load 2>/dev/null || echo "No Telegram message: Telegram is not set up (Alerts menu)."
}

# _dp_keep_error <app> <log file>  - keeps the output of a failed run; the newest 10 per app
_dp_keep_error() {
    local d="$DP_ERRORS/$1" f
    ( umask 077; mkdir -p "$d" && cat "$2" >"$d/$(date '+%Y%m%d-%H%M%S').log" ) || return 0
    for f in $(dp_error_logs "$1" | tail -n +11); do rm -f -- "$d/$f"; done
}

# dp_error_logs <app>  - file names, newest first
dp_error_logs() { ( cd "$DP_ERRORS/$1" 2>/dev/null && printf '%s\n' *.log | grep -E '^[0-9]{8}-[0-9]{6}\.log$' | sort -r ); }

# dp_history <sha7> <result> <url|reason>
dp_history() {
    mkdir -p "$(dirname "$DP_HISTORY")"
    printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%F %T')" "$APP_NAME" "$1" "$2" \
        "$(printf '%s' "$3" | head -n1 | dp_mask "$APP_NAME")" >>"$DP_HISTORY"
}

# _dp_lock_wait  - seconds to wait for the lock: longer than one whole deploy that ends in a
# rollback (build + start twice) can take
_dp_lock_wait() { echo $(( 2 * DP_BUILD_TIMEOUT + 2 * DP_WAIT + 300 )); }

# _dp_locked <app> <function> <args...>  - runs it under the app's deploy lock
_dp_locked() {
    local app=$1; shift
    mkdir -p "$STATE_DIR"
    (
        if ! flock -w "$(_dp_lock_wait)" 9; then
            echo "another deploy of $app is still running"
            dp_notify fail "Deploy FAILED: $app - - another deploy of $app is still running"
            exit 1
        fi
        "$@"
    ) 9>"$STATE_DIR/deploy-$app.lock"
}

# dp_change_locked <app> <function> <args...>  - a change from the menu, under the same lock: it
# does not wait for a deploy. 1 + DP_REASON (the function runs in a subshell)
dp_change_locked() {
    local app=$1 why rc; shift
    why=$(mktemp); mkdir -p "$STATE_DIR"
    (
        if ! flock -w "${DP_MODE_LOCK_WAIT:-10}" 9; then DP_REASON="a deploy of $app is running - try again when it is done"; false
        else "$@"; fi
        rc=$?; printf '%s' "$DP_REASON" >"$why"; exit "$rc"
    ) 9>>"$STATE_DIR/deploy-$app.lock"
    rc=$?; DP_REASON=$(cat "$why"); rm -f "$why"
    return "$rc"
}

# dp_deploy <app>  - 0 only when the new version runs, answers and is online
dp_deploy() {
    local app=${1:-} rc
    if ! dp_valid_app "$app" || ! dp_app_load "$app"; then echo "Unknown app: $app"; return 1; fi
    _dp_locked "$app" _dp_deploy_run 2>&1 | dp_mask "$app" | tee "$STATE_DIR/deploy-$app.log"
    rc=${PIPESTATUS[0]}
    (( rc == 0 )) || _dp_keep_error "$app" "$STATE_DIR/deploy-$app.log"
    return "$rc"
}

_dp_early_fail() { # sha7 reason
    echo "FAILED: $2"
    dp_history "$1" FAILED "$2"
    dp_notify fail "Deploy FAILED: $APP_NAME $1 - $2"
    return 1
}

# _dp_tell_new_env <names before> <.env>  - which variables the deploy added, and which of
# them have no value yet (names only)
_dp_tell_new_env() {
    local list new empty text
    list=$(dp_env_list "$2" | HAVE=$1 awk -F'\t' 'BEGIN { m = split(ENVIRON["HAVE"], h, "\n"); for (i = 1; i <= m; i++) had[h[i]] = 1 } !($1 in had)')
    [[ -n $list ]] || return 0
    new=$(cut -f1 <<<"$list" | paste -sd, - | sed 's/,/, /g')
    empty=$(awk -F'\t' '$2 == "empty" { print $1 }' <<<"$list" | paste -sd, - | sed 's/,/, /g')
    text="$APP_NAME: new in .env from .env.example: $new"
    [[ -z $empty ]] || text+=$'\n'"Without a value: $empty"$'\n'"If the app needs them: Deploy > Apps > Edit app, item Edit .env, then deploy again."
    echo "==> $text"
    log "deploy: .env of $APP_NAME: added $new"
    if [[ -n $empty ]]; then dp_notify warn "$text"; else dp_notify ok "$text"; fi
}

# _dp_sites_new <previous release or "">  - further frontends the running version just got
# and nobody chose a mode for: said once, when they first run
_dp_sites_new() {
    local s before=""
    [[ -n $DP_SITES_LABELLED ]] || return 0
    [[ -z $1 ]] || before=$(dp_rel_labelled "$1" | xargs)
    for s in $DP_SITES_HERE; do
        [[ $s != "$APP_SERVICE" && $(dp_site_line "$s" | cut -d'|' -f3) == none ]] || continue
        if [[ -n $1 ]]; then [[ " $before " != *" $s "* ]]; else [[ " $DP_SITES_NEW " == *" $s "* ]]; fi && echo "$s"
    done
    return 0
}

# _dp_sites_after  - the new version runs: takes frontends that left the repo offline. What
# Cloudflare refused stays saved, so the next deploy tries again
_dp_sites_after() {
    local s line mode host ts
    for s in $DP_SITES_GONE; do
        line=$(dp_site_line "$s") || continue
        IFS='|' read -r _ _ mode host ts _ <<<"$line"
        echo "==> Frontend $s is no longer in the repo: taking it offline"
        dp_quick_stop "$APP_NAME" "$s"
        dp_app_edit dp_site_del "$s"
        if ! dp_offline "$mode" "$host" "$ts"; then
            dp_app_edit dp_site_set "$line"
            echo "    not finished: $DP_REASON"
            dp_notify warn "$APP_NAME: frontend $s left the repo, but its address $host was not removed: $DP_REASON. The next deploy tries again."
        fi
    done
}

_dp_deploy_run() {
    local env had prev ws sha sha7=- rel prevrel prev7 reason logs msg url out rc new
    dp_app_load "$APP_NAME" || { echo "$APP_NAME was removed"; return 1; }       # it may have changed while waiting
    prev=$(dp_current)
    echo "==> Deploy $APP_NAME ($APP_REPO, branch $APP_BRANCH)"
    dp_compose_version_ok || { _dp_early_fail - "$DP_REASON"; return 1; }
    ws=$(dp_workspace)
    if [[ ! -d $ws ]]; then
        _dp_early_fail - "no checkout yet - push to $APP_BRANCH or run the workflow"; return 1
    fi
    if ! sha=$(dp_git "$ws" rev-parse HEAD 2>/dev/null) || [[ -z $sha ]]; then   # checkout without git = a plain download
        _dp_early_fail - "the checkout has no git history - is git installed on this server? Reinstall the runner to install it"; return 1
    fi
    sha7=${sha:0:7}
    dp_on_branch "$ws" || { _dp_early_fail "$sha7" "this commit is not on $APP_BRANCH - not deployed"; return 1; }

    echo "==> Copying $sha7 into a new release"
    env="$(dp_app_dir "$APP_NAME")/.env" had=$(dp_env_list "$env" | cut -f1)
    rel=$(dp_release_new "$ws" "$sha") || { _dp_early_fail "$sha7" "could not copy the code into $(dp_rel_dir)"; return 1; }
    if ! dp_write_override "$rel"; then
        reason=$DP_REASON; rm -rf -- "${rel:?}"
        _dp_early_fail "$sha7" "$reason"; return 1
    fi
    _dp_tell_new_env "$had" "$env"
    dp_ensure_networks || { _dp_early_fail "$sha7" "$DP_REASON"; return 1; }
    if ! dp_check_compose "$rel"; then
        rm -rf -- "${rel:?}"
        [[ -n $prev ]] && dp_write_override "$(dp_rel_dir)/$prev"
        _dp_early_fail "$sha7" "$DP_REASON"; return 1
    fi

    echo "==> Building"
    out=$(mktemp)
    dp_build "$rel" 2>&1 | tee "$out"; rc=${PIPESTATUS[0]}
    logs=$(_dp_build_error "$out"); rm -f "$out"
    if (( rc != 0 )); then
        echo "FAILED: build failed"
        if [[ -n $prev ]]; then
            dp_write_override "$(dp_rel_dir)/$prev"
            dp_history "$sha7" BUILD-FAILED "build failed"
            _dp_notify_fail "Deploy FAILED: $APP_NAME $sha7 - build failed - still running $(dp_rel_sha "$prev")" "$logs"
        else
            dp_history "$sha7" BUILD-FAILED "build failed"
            _dp_notify_fail "Deploy FAILED: $APP_NAME $sha7 - build failed (first deploy, nothing to roll back to)" "$logs"
        fi
        return 1
    fi

    echo "==> Starting and checking (up to $DP_WAIT s)"
    out=$(mktemp)
    dp_up "$rel" 2>&1 | tee "$out"; rc=${PIPESTATUS[0]}
    logs=$(_dp_excerpt 5 <"$out"); rm -f "$out"
    if (( rc == 0 )) && dp_health_wait "$rel"; then
        dp_set_current "$rel"
        dp_trim_releases "$prev"
        _dp_sites_after
        new=$(_dp_sites_new "${prev:+$(dp_rel_dir)/$prev}" | paste -sd, - | sed 's/,/, /g')
        url=$(dp_urls_text)
        dp_history "$sha7" OK "$(dp_url)"
        if [[ -n $new ]]; then
            msg="$APP_NAME: new frontend $new. Nobody can open it yet: choose public or private in Deploy > Apps > Edit app, item Mode and hostname."
            echo "==> $msg"; dp_notify warn "$msg"
        fi
        if dp_online; then
            echo "==> OK: ${url# - }"
            dp_notify ok "Deploy OK: $APP_NAME $sha7 ($APP_BRANCH)$url"
            log "deploy: $APP_NAME $sha7 OK"
            return 0
        fi
        echo "==> Running, but going online FAILED: $DP_REASON"
        msg=" - but"; (( ${#APP_SITES[@]} == 0 )) || msg=$'\nBut'
        dp_notify fail "Deploy OK: $APP_NAME $sha7 ($APP_BRANCH)$url$msg going online FAILED: $DP_REASON"
        log "FAIL deploy: $APP_NAME $sha7 online: $DP_REASON"
        return 1
    fi

    reason=${DP_REASON:-docker compose up failed}
    echo "FAILED: $reason"
    (( rc != 0 )) || logs=""                         # what "up" said matters only when it failed
    out=$(dp_service_logs "$rel" "${DP_BAD_SERVICE:-}")
    echo "==> Logs of ${DP_BAD_SERVICE:-all services}"; printf '%s\n' "$out"
    logs+=${logs:+$'\n'}$(_dp_excerpt <<<"$out")
    if [[ -n $prev ]]; then
        prevrel="$(dp_rel_dir)/$prev" prev7=$(dp_rel_sha "$prev")
        echo "==> Rolling back to $prev7"
        if dp_write_override "$prevrel" && dp_build "$prevrel" && dp_up "$prevrel" && dp_health_wait "$prevrel"; then
            msg="Deploy FAILED: $APP_NAME $sha7 - $reason - rolled back to $prev7"
            dp_history "$sha7" ROLLED-BACK "$reason"
        else
            msg="Deploy FAILED: $APP_NAME $sha7 - $reason - rollback to $prev7 also FAILED"
            dp_history "$sha7" FAILED "$reason; rollback failed"
        fi
    else
        dp_compose "$rel" down >/dev/null 2>&1
        msg="Deploy FAILED: $APP_NAME $sha7 - $reason (first deploy, nothing to roll back to)"
        dp_history "$sha7" FAILED "$reason"
    fi
    echo "$msg"
    log "FAIL deploy: $APP_NAME $sha7: $reason"
    _dp_notify_fail "$msg" "$logs"
    return 1
}

# dp_rollback <app> <release-name>  - run an earlier release again
dp_rollback() {
    local app=${1:-} name=${2:-}
    if ! dp_valid_app "$app" || ! dp_app_load "$app"; then echo "Unknown app: $app"; return 1; fi
    [[ $name =~ ^[0-9]{8}-[0-9]{6}-[0-9a-f]{7}$ && -d $(dp_rel_dir)/$name ]] || { echo "No such release: $name"; return 1; }
    local out rc; out=$(mktemp)
    _dp_locked "$app" _dp_rollback_run "$name" 2>&1 | dp_mask "$app" | tee "$out"
    rc=${PIPESTATUS[0]}
    (( rc == 0 )) || _dp_keep_error "$app" "$out"
    rm -f "$out"
    return "$rc"
}

_dp_rollback_run() {
    local name=$1 rel prev sha7
    dp_app_load "$APP_NAME" || { echo "$APP_NAME was removed"; return 1; }
    rel="$(dp_rel_dir)/$name" sha7=$(dp_rel_sha "$name") prev=$(dp_current)
    echo "==> Rolling $APP_NAME back to $sha7"
    if dp_write_override "$rel" && dp_build "$rel" && dp_up "$rel" && dp_health_wait "$rel"; then
        dp_set_current "$rel"
        if (( ${#APP_SITES[@]} )) && ! dp_online; then     # an older version may use other ports
            echo "==> Running, but going online FAILED: $DP_REASON"
            dp_notify warn "Rollback of $APP_NAME: going online FAILED: $DP_REASON"
        fi
        dp_history "$sha7" ROLLBACK "$(dp_url)"
        dp_notify ok "Rollback OK: $APP_NAME to $sha7"
        log "deploy: $APP_NAME rolled back to $sha7"
        echo "==> OK"
        return 0
    fi
    local reason=${DP_REASON:-docker compose up failed}
    echo "FAILED: $reason"
    dp_history "$sha7" FAILED "rollback: $reason"
    local logs=""
    if [[ -n ${DP_BAD_SERVICE:-} ]]; then logs=$(dp_service_logs "$rel" "$DP_BAD_SERVICE"); printf '%s\n' "$logs"; fi
    _dp_notify_fail "Rollback FAILED: $APP_NAME to $sha7 - $reason" "$(_dp_excerpt <<<"$logs")"
    if [[ -n $prev && $prev != "$name" ]]; then
        echo "==> Starting $(dp_rel_sha "$prev") again"
        dp_write_override "$(dp_rel_dir)/$prev"
        dp_build "$(dp_rel_dir)/$prev" && dp_up "$(dp_rel_dir)/$prev" >/dev/null 2>&1
    fi
    return 1
}

dp_deploy_cli() { dp_deploy "${1:-}"; }
