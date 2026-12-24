# shellcheck shell=bash
# =============================================================================
#  47-deploy/online.sh - put the loaded app on the internet (Cloudflare) or the
#  tailnet (Tailscale), take it off again, and its address
# =============================================================================

# dp_online  - for the loaded app; 1 + DP_REASON on error
dp_online() {
    DP_REASON=""
    case $APP_MODE in
        public)
            dp_cf_ready || return 0
            [[ -n $APP_HOST ]] || return 0
            dp_cf_dns_add "$APP_HOST" && dp_cf_apply_ingress || { DP_REASON=$DP_CF_ERROR; return 1; } ;;
        private)
            dp_ts_serve_on "$APP_TS_PORT" "$APP_LOCAL_PORT" || return 1 ;;
    esac
    return 0
}

# dp_offline <old_mode> <old_host> <old_ts_port>  - call after app.conf changed or
# was removed; tries every step, 1 + DP_REASON when a Cloudflare call failed
dp_offline() {
    local mode=$1 host=$2 ts=$3 rc=0
    DP_REASON=""
    case $mode in
        public)
            dp_cf_ready || return 0
            if [[ -n $host ]] && ! dp_cf_dns_del "$host"; then rc=1; DP_REASON=$DP_CF_ERROR; fi
            if ! dp_cf_apply_ingress; then rc=1; DP_REASON=${DP_REASON:-$DP_CF_ERROR}; fi ;;
        private)
            [[ -n $ts ]] && dp_ts_serve_off "$ts" ;;
    esac
    return $rc
}

# dp_url  - where the loaded app can be opened
dp_url() {
    case $APP_MODE in
        public)  if dp_cf_ready && [[ -n $APP_HOST ]]; then echo "https://$APP_HOST"
                 else echo "no domain yet - use Quick test link"; fi ;;
        private) dp_ts_url "$APP_TS_PORT" ;;
        *)       echo "http://127.0.0.1:$APP_LOCAL_PORT (this server only)" ;;
    esac
}
