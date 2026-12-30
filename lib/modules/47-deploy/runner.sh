# shellcheck shell=bash
# =============================================================================
#  47-deploy/runner.sh - one self-hosted GitHub Actions runner per app, run as
#  the gh-runner user, which may only sudo "server-manager.sh --deploy <app>"
# =============================================================================

DP_BASE_FALLBACK=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." 2>/dev/null && pwd)

dp_base_dir() { printf '%s' "${SM_BASE_DIR:-$DP_BASE_FALLBACK}"; }

dp_runner_user_ensure() {
    getent passwd "$DP_RUNNER_USER" >/dev/null 2>&1 && return 0
    useradd --system --create-home --home-dir "$DP_RUNNER_HOME" --shell /usr/sbin/nologin "$DP_RUNNER_USER" &&
        log "deploy: created user $DP_RUNNER_USER"
}

# this folder, and the ones the tool was moved from: workflows on GitHub may still name those
dp_sudoers_text() {
    local d
    { dp_base_dir; echo; cat "$TOOL_OLD_DIRS" 2>/dev/null; } | awk 'NF && !seen[$0]++' | while IFS= read -r d; do
        printf '%s ALL=(root) NOPASSWD: %s/server-manager.sh --deploy *\n' "$DP_RUNNER_USER" "$d"
    done
}

# dp_sudoers_install  - checked with visudo before it is put in place
dp_sudoers_install() {
    local tmp; tmp=$(mktemp)
    dp_sudoers_text >"$tmp"; chmod 440 "$tmp"
    if ! visudo -cf "$tmp" >/dev/null 2>&1; then rm -f "$tmp"; DP_REASON="the sudo rule did not pass visudo"; return 1; fi
    mkdir -p "$(dirname "$DP_SUDOERS")"
    mv -f "$tmp" "$DP_SUDOERS" && chmod 440 "$DP_SUDOERS" && chown root:root "$DP_SUDOERS" 2>/dev/null
    return 0
}

dp_runner_arch() {
    case $(uname -m) in
        x86_64)        echo x64 ;;
        aarch64|arm64) echo arm64 ;;
        *)             return 1 ;;
    esac
}

dp_runner_latest() {
    local v
    v=$(curl -fsSL -m 30 https://api.github.com/repos/actions/runner/releases/latest 2>/dev/null | jq -r '.tag_name // empty' 2>/dev/null)
    v=${v#v}
    [[ $v =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
    echo "$v"
}

# dp_runner_install <app> <registration token>  - uses the loaded app's APP_REPO
dp_runner_install() {
    local app=$1 tok=$2 dir v arch
    dir="$DP_RUNNER_DIR/$app"
    [[ $tok =~ ^[A-Za-z0-9]+$ ]] || { DP_REASON="that does not look like a runner registration token"; return 1; }
    dp_need_jq || { DP_REASON="jq could not be installed"; return 1; }
    dp_need_git || { DP_REASON="git could not be installed"; return 1; }
    arch=$(dp_runner_arch) || { DP_REASON="this CPU ($(uname -m)) has no GitHub runner"; return 1; }
    v=$(dp_runner_latest) || { DP_REASON="could not find the latest runner version on GitHub"; return 1; }
    dp_runner_user_ensure || { DP_REASON="could not create user $DP_RUNNER_USER"; return 1; }
    dp_sudoers_install || return 1
    [[ -f $dir/.service ]] && dp_runner_remove "$app"
    mkdir -p "$dir"; chmod 755 "$DP_RUNNER_DIR" "$dir"
    if ! curl -fsSL -m 300 -o "$dir/runner.tgz" \
        "https://github.com/actions/runner/releases/download/v$v/actions-runner-linux-$arch-$v.tar.gz" ||
       ! tar -xzf "$dir/runner.tgz" -C "$dir"; then
        rm -rf -- "${dir:?}"; DP_REASON="could not download the GitHub runner $v"; return 1
    fi
    rm -f "$dir/runner.tgz"
    [[ -x $dir/bin/installdependencies.sh ]] && "$dir/bin/installdependencies.sh" >/dev/null 2>&1
    chown -R "$DP_RUNNER_USER:$DP_RUNNER_USER" "$dir"
    if ! ( cd "$dir" && runuser -u "$DP_RUNNER_USER" -- ./config.sh --unattended \
            --url "https://github.com/$APP_REPO" --token "$tok" --name "$(hostname)-$app" \
            --labels "sm-$app" --replace >/dev/null 2>&1 ); then
        rm -rf -- "${dir:?}"; DP_REASON="GitHub refused the runner - the token is valid for 1 hour, get a new one"; return 1
    fi
    if ! ( cd "$dir" && ./svc.sh install "$DP_RUNNER_USER" >/dev/null 2>&1 && ./svc.sh start >/dev/null 2>&1 ); then
        DP_REASON="the runner was registered but its service did not start"; return 1
    fi
    log "deploy: runner installed for $app ($APP_REPO)"
}

# dp_runner_state <app>  - running | stopped | not installed
dp_runner_state() {
    local f="$DP_RUNNER_DIR/$1/.service" unit
    [[ -f $f ]] || { echo "not installed"; return 0; }
    unit=$(head -n1 "$f")
    if [[ $(systemctl is-active "$unit" 2>/dev/null) == active ]]; then echo running; else echo stopped; fi
}

# dp_runner_remove <app> [removal token]
dp_runner_remove() {
    local app=$1 tok=${2:-} dir="$DP_RUNNER_DIR/$1"
    [[ -d $dir ]] || return 0
    ( cd "$dir" && { ./svc.sh stop; ./svc.sh uninstall; } >/dev/null 2>&1 )
    if [[ $tok =~ ^[A-Za-z0-9]+$ ]]; then
        ( cd "$dir" && runuser -u "$DP_RUNNER_USER" -- ./config.sh remove --token "$tok" >/dev/null 2>&1 )
    fi
    rm -rf -- "${dir:?}"
    log "deploy: runner removed for $app"
}

# dp_workflow_text <app>  - .github/workflows/deploy.yml for the loaded app
dp_workflow_text() {
    cat <<EOT
name: deploy
on:
  push:
    branches: [$APP_BRANCH]
  workflow_dispatch:
jobs:
  deploy:
    runs-on: [self-hosted, sm-$1]
    concurrency: deploy-$1
    steps:
      - uses: actions/checkout@v4
      - run: sudo $(dp_base_dir)/server-manager.sh --deploy $1
EOT
}
