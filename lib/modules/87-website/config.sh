# shellcheck shell=bash
# =============================================================================
#  87-website/config.sh - names, paths and settings (web.conf)
# =============================================================================

WB_CONF="$CONF_DIR/web.conf"                       # also read by the web process (systemd)
WB_USER=server-manager-web
WB_UNIT=server-manager-web                         # the web process
WB_READ=server-manager-web-read                    # .socket + @.service: the root reader
WB_UNIT_DIR=${WB_UNIT_DIR:-/etc/systemd/system}
WB_SOCKET=/run/server-manager-web-read.sock
WB_HISTORY=${WB_HISTORY:-/var/lib/server-manager-web}
WB_DEFAULT_PORT=9001

WB_KEYS=(WB_OWNER WB_HOST WB_PORT WB_LOCAL_PORT WB_LOGIN WB_PASS)      # WB_PASS: a hash

wb_valid_owner() { [[ $1 =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+$ && ${#1} -le 200 ]]; }

wb_valid_login() { [[ $1 =~ ^[A-Za-z0-9._@-]{1,40}$ ]]; }

wb_load() {
    WB_OWNER="" WB_HOST="" WB_PORT=$WB_DEFAULT_PORT WB_LOCAL_PORT="" WB_LOGIN="" WB_PASS=""
    [[ -f $WB_CONF ]] || return 1
    local k v
    while IFS='=' read -r k v; do
        case $k in
            WB_OWNER)              wb_valid_owner "$v" && WB_OWNER=$v ;;
            WB_HOST)               [[ $v =~ ^[A-Za-z0-9.-]+$ ]] && WB_HOST=$v ;;
            WB_LOGIN)              wb_valid_login "$v" && WB_LOGIN=$v ;;
            WB_PASS)               [[ $v =~ ^scrypt:[0-9a-f:]+$ ]] && WB_PASS=$v ;;
            WB_PORT|WB_LOCAL_PORT) dp_valid_port "$v" && printf -v "$k" '%s' "$v" ;;
        esac
    done <"$WB_CONF"
    return 0
}

wb_save() {
    local k
    mkdir -p "$CONF_DIR"
    ( umask 077
      { echo "# server-manager website - edit from the menu: Website"
        for k in "${WB_KEYS[@]}"; do printf '%s=%s\n' "$k" "${!k}"; done; } >"$WB_CONF" )
    chmod 600 "$WB_CONF"
}

wb_has_login() { [[ -n $WB_LOGIN && -n $WB_PASS ]]; }
wb_url() { echo "https://$WB_HOST:$WB_PORT"; }
wb_enabled() { has_systemd && systemctl is-enabled "$WB_UNIT.service" >/dev/null 2>&1; }
