# shellcheck shell=bash
# =============================================================================
#  47-deploy/deploy.sh - one deploy: checkout -> release -> build -> start ->
#  health -> online, or roll back; Telegram + history; one at a time per app
# =============================================================================

# dp_notify ok|fail <text>  - Telegram (like the Database menu), .env values hidden
dp_notify() { db_notify "$1" "$(printf '%s' "$2" | dp_mask "$APP_NAME")"; }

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

# dp_deploy <app>  - 0 only when the new version runs, answers and is online
dp_deploy() {
    local app=${1:-} rc
    if ! dp_valid_app "$app" || ! dp_app_load "$app"; then echo "Unknown app: $app"; return 1; fi
    _dp_locked "$app" _dp_deploy_run 2>&1 | dp_mask "$app" | tee "$STATE_DIR/deploy-$app.log"
    rc=${PIPESTATUS[0]}
    return "$rc"
}

_dp_early_fail() { # sha7 reason
    echo "FAILED: $2"
    dp_history "$1" FAILED "$2"
    dp_notify fail "Deploy FAILED: $APP_NAME $1 - $2"
    return 1
}

_dp_deploy_run() {
    local prev ws sha sha7=- rel prevrel prev7 reason logs msg url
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
    rel=$(dp_release_new "$ws" "$sha") || { _dp_early_fail "$sha7" "could not copy the code into $(dp_rel_dir)"; return 1; }
    dp_ensure_networks || { _dp_early_fail "$sha7" "$DP_REASON"; return 1; }
    if ! dp_check_compose "$rel"; then
        rm -rf -- "${rel:?}"
        [[ -n $prev ]] && dp_write_override "$(dp_rel_dir)/$prev"
        _dp_early_fail "$sha7" "$DP_REASON"; return 1
    fi

    echo "==> Building"
    if ! dp_build "$rel"; then
        echo "FAILED: build failed"
        if [[ -n $prev ]]; then
            dp_write_override "$(dp_rel_dir)/$prev"
            dp_history "$sha7" BUILD-FAILED "build failed"
            dp_notify fail "Deploy FAILED: $APP_NAME $sha7 - build failed - still running $(dp_rel_sha "$prev")"
        else
            dp_history "$sha7" BUILD-FAILED "build failed"
            dp_notify fail "Deploy FAILED: $APP_NAME $sha7 - build failed (first deploy, nothing to roll back to)"
        fi
        return 1
    fi

    echo "==> Starting and checking (up to $DP_WAIT s)"
    if dp_up "$rel" && dp_health_wait "$rel"; then
        dp_set_current "$rel"
        dp_trim_releases "$prev"
        url=$(dp_url)
        dp_history "$sha7" OK "$url"
        if dp_online; then
            echo "==> OK: $url"
            dp_notify ok "Deploy OK: $APP_NAME $sha7 ($APP_BRANCH) - $url"
            log "deploy: $APP_NAME $sha7 OK"
            return 0
        fi
        echo "==> Running, but going online FAILED: $DP_REASON"
        dp_notify fail "Deploy OK: $APP_NAME $sha7 ($APP_BRANCH) - $url - but going online FAILED: $DP_REASON"
        log "FAIL deploy: $APP_NAME $sha7 online: $DP_REASON"
        return 1
    fi

    reason=${DP_REASON:-docker compose up failed}
    echo "FAILED: $reason"
    logs=""
    if [[ -n ${DP_BAD_SERVICE:-} ]]; then logs=$(dp_service_logs "$rel" "$DP_BAD_SERVICE"); printf '%s\n' "$logs"; fi
    if [[ -n $prev ]]; then
        prevrel="$(dp_rel_dir)/$prev" prev7=$(dp_rel_sha "$prev")
        echo "==> Rolling back to $prev7"
        dp_write_override "$prevrel"
        if dp_build "$prevrel" && dp_up "$prevrel" && dp_health_wait "$prevrel"; then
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
    dp_notify fail "$msg${logs:+$'\n'$logs}"
    return 1
}

# dp_rollback <app> <release-name>  - run an earlier release again
dp_rollback() {
    local app=${1:-} name=${2:-}
    if ! dp_valid_app "$app" || ! dp_app_load "$app"; then echo "Unknown app: $app"; return 1; fi
    [[ $name =~ ^[0-9]{8}-[0-9]{6}-[0-9a-f]{7}$ && -d $(dp_rel_dir)/$name ]] || { echo "No such release: $name"; return 1; }
    _dp_locked "$app" _dp_rollback_run "$name" 2>&1 | dp_mask "$app"
    return "${PIPESTATUS[0]}"
}

_dp_rollback_run() {
    local name=$1 rel prev sha7
    rel="$(dp_rel_dir)/$name" sha7=$(dp_rel_sha "$name") prev=$(dp_current)
    echo "==> Rolling $APP_NAME back to $sha7"
    dp_write_override "$rel"
    if dp_build "$rel" && dp_up "$rel" && dp_health_wait "$rel"; then
        dp_set_current "$rel"
        dp_history "$sha7" ROLLBACK "$(dp_url)"
        dp_notify ok "Rollback OK: $APP_NAME to $sha7"
        log "deploy: $APP_NAME rolled back to $sha7"
        echo "==> OK"
        return 0
    fi
    local reason=${DP_REASON:-docker compose up failed}
    echo "FAILED: $reason"
    dp_history "$sha7" FAILED "rollback: $reason"
    dp_notify fail "Rollback FAILED: $APP_NAME to $sha7 - $reason"
    if [[ -n $prev && $prev != "$name" ]]; then
        echo "==> Starting $(dp_rel_sha "$prev") again"
        dp_write_override "$(dp_rel_dir)/$prev"
        dp_build "$(dp_rel_dir)/$prev" && dp_up "$(dp_rel_dir)/$prev" >/dev/null 2>&1
    fi
    return 1
}

dp_deploy_cli() { dp_deploy "${1:-}"; }
