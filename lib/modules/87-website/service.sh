# shellcheck shell=bash
# =============================================================================
#  87-website/service.sh - turning the website on and off
#    server-manager-web.service       the page: own user, no rights, 127.0.0.1 only
#    server-manager-web-read.socket   starts server-manager.sh --web-read as root for
#                                     each question; only the user above can open it
#    tailscale serve :9001            HTTPS on the tailnet, says who is asking
# =============================================================================

wb_unit_web() {
    cat <<EOF
# Created by server-manager (Website). Turn off from the menu: Website.
[Unit]
Description=server-manager website
After=network.target tailscaled.service
Requires=$WB_READ.socket

[Service]
User=$WB_USER
EnvironmentFile=$WB_CONF
Environment=WB_SOCKET=$WB_SOCKET
BindReadOnlyPaths="$BASE_DIR/lib/modules/87-website":/run/server-manager-web-app
ExecStart=/usr/bin/python3 -I -B /run/server-manager-web-app/server.py
Restart=on-failure
RestartSec=5
StateDirectory=server-manager-web
StateDirectoryMode=0700
UMask=0077
NoNewPrivileges=yes
CapabilityBoundingSet=
ProtectSystem=strict
ProtectHome=yes
ProtectProc=invisible
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
PrivateTmp=yes
PrivateDevices=yes
RestrictNamespaces=yes
RestrictSUIDSGID=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
RestrictAddressFamilies=AF_UNIX AF_INET
IPAddressDeny=any
IPAddressAllow=localhost
SystemCallFilter=@system-service
MemoryMax=200M
TasksMax=100

[Install]
WantedBy=multi-user.target
EOF
}

wb_unit_socket() {
    cat <<EOF
# Created by server-manager (Website)
[Unit]
Description=server-manager website - questions to the read-only reader

[Socket]
ListenStream=$WB_SOCKET
SocketUser=$WB_USER
SocketMode=0600
Accept=yes
MaxConnections=4

[Install]
WantedBy=sockets.target
EOF
}

# ProtectSystem: whatever the reader runs, it cannot write outside its own state folder.
# ufw and iptables must open their lock files for writing even to tell the state (without
# that the firewall looks off); after a boot the files are not there yet, so make them first
wb_unit_reader() {
    cat <<EOF
# Created by server-manager (Website). Reads one topic and ends.
[Unit]
Description=server-manager website reader
CollectMode=inactive-or-failed

[Service]
ExecStartPre=-+/usr/bin/touch /run/ufw.lock /run/xtables.lock
ExecStart=/bin/bash "$BASE_DIR/server-manager.sh" --web-read
StandardInput=socket
StandardOutput=socket
StandardError=null
RuntimeMaxSec=20
Nice=10
LogLevelMax=warning
NoNewPrivileges=yes
ProtectSystem=strict
ReadWritePaths=$STATE_DIR $LOG_FILE
ReadWritePaths=-/run/ufw.lock -/run/xtables.lock
RuntimeDirectory=sshd
RuntimeDirectoryPreserve=yes
ProtectHome=read-only
PrivateTmp=yes
ProtectKernelModules=yes
EOF
}

_wb_units_write() {
    wb_unit_web    >"$WB_UNIT_DIR/$WB_UNIT.service" &&
    wb_unit_socket >"$WB_UNIT_DIR/$WB_READ.socket" &&
    wb_unit_reader >"$WB_UNIT_DIR/$WB_READ@.service" && systemctl daemon-reload
}

# the account that owns this server on the tailnet; nothing for a tagged server
wb_ts_owner() {
    local o; o=$(tailscale status --json 2>/dev/null | jq -r '(.Self.UserID | tostring) as $id | .User[$id].LoginName // empty' 2>/dev/null)
    wb_valid_owner "$o" && echo "$o"
}

# wb_ask_owner <title> <current>  - prints one of the accounts in the tailnet
wb_ask_owner() {
    local o items=()
    while read -r o; do wb_valid_owner "$o" && items+=("$o" ""); done < <(tailscale status --json 2>/dev/null | jq -r '.User // {} | .[].LoginName' 2>/dev/null | sort -u)
    choose "$1" "Which Tailscale account may open the website?" "$2" "The Tailscale log in name that may open the website:" "${items[@]}"
}

# who already uses the Tailscale port: an app's name, "another program", or nothing
_wb_port_user() {
    local a
    for a in $(dp_list_apps); do ( dp_app_load "$a" && dp_site_list | cut -d'|' -f5 | grep -qx "$1" ) && { echo "the app $a"; return; }; done
    tailscale serve status --json 2>/dev/null | jq -e --arg p "$1" '.TCP[$p]' >/dev/null 2>&1 && echo "another program"
}

# wb_healthy  - waits until the page answers the owner (this shell is root, like tailscaled).
# 401 = it knows the account and asks for the password, which is as far as this can go
wb_healthy() {
    local i code
    for (( i = 0; i < ${WB_WAIT:-15}; i++ )); do
        code=$(curl -s -o /dev/null --noproxy '*' -m 5 -w '%{http_code}' -H "Host: $WB_HOST:$WB_PORT" \
               -H "Tailscale-User-Login: $WB_OWNER" "http://127.0.0.1:$WB_LOCAL_PORT/api/live" 2>/dev/null)
        [[ $code == 401 ]] && return 0
        sleep 1
    done
    return 1
}

# wb_sessions list | kick <id or all>  - the logged in devices. Runs as the page's own user:
# that user can write in the folder, so root should not follow what is in there.
wb_sessions() {
    getent passwd "$WB_USER" >/dev/null 2>&1 || return 0
    local a=(sessions "$WB_HISTORY/sessions"); [[ $1 == kick ]] && a=(kick "$WB_HISTORY/sessions" "$2")
    ( cd / && runuser -u "$WB_USER" -- /usr/bin/python3 -I -B - "${a[@]}" ) <"$BASE_DIR/lib/modules/87-website/server.py" 2>/dev/null
}

# wb_ask_login  - asks for the user name and password, sets WB_LOGIN and WB_PASS
wb_ask_login() {
    local t="User name and password" u p1 p2
    while :; do
        u=$(ui_input "$t" "User name for the website:" "${WB_LOGIN:-admin}") || return 1
        wb_valid_login "$u" && break
        ui_msg "$t" "Use letters, numbers and . _ @ - (at most 40)."
    done
    while :; do
        p1=$(ui_password "$t" "Password for $u (8 characters or more):") || return 1
        (( ${#p1} >= 8 && ${#p1} <= 200 )) || { ui_msg "$t" "The password needs 8 to 200 characters."; continue; }
        p2=$(ui_password "$t" "The same password again:") || return 1
        [[ $p1 == "$p2" ]] && break
        ui_msg "$t" "The two passwords are not the same."
    done
    p1=$(printf '%s\n' "$p1" | /usr/bin/python3 -I -B "$BASE_DIR/lib/modules/87-website/server.py" hash 2>/dev/null)
    [[ $p1 == scrypt:* ]] || { ui_msg "$t" "The password could not be saved."; return 1; }
    WB_LOGIN=$u WB_PASS=$p1
}

# removes everything turning on made, except the history. ${x:?} stops instead of
# deleting the wrong thing when a name is empty.
_wb_remove() {
    systemctl disable --now "$WB_UNIT.service" "$WB_READ.socket" >/dev/null 2>&1
    wb_sessions kick all
    rm -f -- "${WB_UNIT_DIR:?}/${WB_UNIT:?}.service" "${WB_UNIT_DIR:?}/${WB_READ:?}.socket" "${WB_UNIT_DIR:?}/${WB_READ:?}@.service"
    systemctl daemon-reload >/dev/null 2>&1
    rm -f -- "${WB_CONF:?}" "${WB_SOCKET:?}" "${STATE_DIR:?}/website-version"
    getent passwd "$WB_USER" >/dev/null 2>&1 && userdel "$WB_USER" >/dev/null 2>&1
    return 0
}

_wb_fail() { _wb_remove; log "FAIL website: $1"; ui_msg "Website" "The website was not turned on: $1
Nothing was left behind."; return 1; }

wb_need_python() {
    [[ -x /usr/bin/python3 ]] || run_visible "Installing Python" apt-get install -y python3
    /usr/bin/python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))' 2>/dev/null
}

wb_on() {
    local t="Website" used host
    has_systemd || { ui_msg "$t" "The website needs systemd."; return 1; }
    if ! dp_ts_installed || ! host=$(dp_ts_dnsname); then
        ui_msg "$t" "The website is only reachable through Tailscale, and this server is not
connected to it yet. First: Deploy > Tailscale > Install, then Log in."; return 1
    fi
    dp_need_jq || { ui_msg "$t" "jq could not be installed."; return 1; }
    wb_need_python || { ui_msg "$t" "Python 3.8 or newer is needed and could not be installed."; return 1; }
    wb_load; WB_HOST=$host
    used=$(_wb_port_user "$WB_PORT")
    [[ -z $used ]] || { ui_msg "$t" "Port $WB_PORT is already used on Tailscale by $used."; return 1; }
    WB_OWNER=$(wb_ts_owner) || WB_OWNER=$(wb_ask_owner "$t" "") || return 1
    wb_valid_owner "$WB_OWNER" || { ui_msg "$t" "That is not a Tailscale log in name (name@example.com)."; return 1; }
    ui_yesno "$t" "Turn on the website?

Address  : $(wb_url)
Opens for: $WB_OWNER, and nobody else,
           after logging in with a user name and password

It only shows things. It cannot change the server, and passwords,
tokens and .env values are hidden." || return 1
    wb_has_login || wb_ask_login || return 1             # already there after a restore

    WB_LOCAL_PORT=$(dp_free_port 19001)
    getent passwd "$WB_USER" >/dev/null 2>&1 ||
        useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin "$WB_USER" ||
        { _wb_fail "the user $WB_USER could not be made"; return 1; }
    wb_save
    _wb_units_write || { _wb_fail "systemd did not take its settings"; return 1; }
    systemctl enable --now "$WB_READ.socket" "$WB_UNIT.service" >/dev/null 2>&1 && wb_healthy ||
        { _wb_fail "it did not start
$(journalctl -u "$WB_UNIT" -n 5 --no-pager -q -o cat 2>/dev/null)"; return 1; }
    dp_ts_serve_on "$WB_PORT" "$WB_LOCAL_PORT" || { _wb_fail "$DP_REASON"; return 1; }
    echo "$VERSION" >"$STATE_DIR/website-version"
    log "website: ON $(wb_url) for $WB_OWNER"
    wb_address_page
}

# wb_off [yes]  - yes = the history goes too
wb_off() {
    wb_load
    dp_ts_serve_off "$WB_PORT"
    _wb_remove
    if [[ ${1:-} == yes ]]; then
        rm -f -- "${WB_HISTORY:?}/minute" "${WB_HISTORY:?}/quarter" "${WB_HISTORY:?}/minute.new" "${WB_HISTORY:?}/quarter.new"
        rmdir -- "${WB_HISTORY:?}" 2>/dev/null
    fi
    log "website: OFF"
    return 0
}

wb_restart() { systemctl restart "$WB_UNIT.service" >/dev/null 2>&1; }

# called when the tool starts: after an update (or going back) the units are written again
# and the page starts from the new files
wb_after_update() {
    [[ $(cat "$STATE_DIR/website-version" 2>/dev/null) != "$VERSION" ]] || return 0
    wb_enabled && wb_load || return 0
    _wb_units_write && wb_restart && log "website: restarted for v$VERSION"
    echo "$VERSION" >"$STATE_DIR/website-version"
    wb_has_login || ui_msg "Website" "The website now asks for a user name and password, and shows nothing
until you set them: Website > User name and password."
}

# wb_before_rollback <folder of that version>  - a version without the website
# cannot run it, and one without the password would open without asking
wb_before_rollback() {
    grep -qs WB_PASS "$1/lib/modules/87-website/config.sh" && return 0
    wb_enabled || return 0
    wb_off
    ui_msg "Website" "That version has no website, or one without a password, so the website
was turned off.
Its history is kept. After the next update: Website > Turn on."
}
