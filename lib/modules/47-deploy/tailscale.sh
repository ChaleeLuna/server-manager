# shellcheck shell=bash
# =============================================================================
#  47-deploy/tailscale.sh - private apps: one tailnet name for this server,
#  one HTTPS port per app (tailscale serve -> 127.0.0.1:<local port>)
# =============================================================================

dp_ts_installed() { command -v tailscale >/dev/null 2>&1; }

dp_ts_install() {
    ui_yesno "Tailscale" "Install Tailscale with its official install script
(https://tailscale.com/install.sh)?" || return 1
    run_visible "Installing Tailscale" bash -c 'curl -fsSL https://tailscale.com/install.sh | sh'
    dp_ts_installed && log "deploy: Tailscale installed"
}

dp_ts_login() { run_visible "Tailscale log in - open the link it prints" tailscale up; }

# dp_ts_dnsname  - this machine's tailnet name, e.g. server.tail1234.ts.net
dp_ts_dnsname() {
    local n
    n=$(tailscale status --json 2>/dev/null | jq -r '.Self.DNSName // empty' 2>/dev/null)
    n=${n%.}
    [[ -n $n ]] || return 1
    echo "$n"
}

# dp_ts_serve_on <ts_port> <local_port>
dp_ts_serve_on() {
    local out
    if out=$(tailscale serve --bg --https="$1" "http://127.0.0.1:$2" 2>&1); then
        log "deploy: tailscale serve :$1 -> 127.0.0.1:$2"; return 0
    fi
    DP_REASON="tailscale serve failed: $(head -n1 <<<"$out")"
    shopt -s nocasematch
    [[ $out == *https* ]] && DP_REASON+=" - turn on HTTPS Certificates in the Tailscale admin console (DNS page)"
    shopt -u nocasematch
    return 1
}

dp_ts_serve_off() { tailscale serve --https="$1" off >/dev/null 2>&1; log "deploy: tailscale serve :$1 off"; return 0; }

dp_ts_url() { local n; n=$(dp_ts_dnsname) || n="<this server's tailnet name>"; echo "https://$n:$1"; }
