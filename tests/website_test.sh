#!/usr/bin/env bash
# Tests for lib/modules/87-website (secret filter, reader, turning on and off) -
# run with tests/run.sh (Docker). docker, systemctl, tailscale and others are stubs;
# tests redefine _<cmd>_reply to answer.
# shellcheck disable=SC2030,SC2031,SC1090,SC1091,SC2034
source /src/tests/assert.sh

setup_env() {
    T=$(mktemp -d)
    source /src/lib/core.sh
    CONF_DIR=$T/etc STATE_DIR=$T/state LOG_FILE=$T/sm.log ADMIN=root UI=plain
    mkdir -p "$CONF_DIR" "$STATE_DIR"
    register_module() { :; }
    local f
    for f in /src/lib/ui.sh /src/lib/shared/*.sh /src/lib/modules/*/module.sh; do source "$f"; done
    CACHE_DIR=$STATE_DIR/cache OPT_DIR=$STATE_DIR/optimize
    BASE_DIR=/src
    mkdir -p "$AL_STATE/active" "$T/bin" "$T/units"
    touch "$T/all.log" "$T/ui.log" "$LOG_FILE"
    WB_UNIT_DIR=$T/units

    local c
    for c in docker systemctl tailscale journalctl ufw fail2ban-client useradd userdel curl; do
        touch "$T/$c.log"
        eval "$c() { echo \"$c \$*\" >>\"\$T/$c.log\"; echo \"$c \$*\" >>\"\$T/all.log\"; _${c//-/_}_reply \"\$@\"; }"
        eval "_${c//-/_}_reply() { return 0; }"
    done
    has_systemd() { return 0; }
    security_updates_count() { echo 0; }
    public_ip() { echo 203.0.113.7; }
    ui_msg()   { printf 'MSG %s\n%s\n' "$1" "$2" >>"$T/ui.log"; }
    ui_text()  { echo "TEXT $1" >>"$T/ui.log"; cat >>"$T/ui.log"; }
    ui_info()  { :; }
    ui_yesno() { printf 'YESNO %s\n%s\n' "$1" "$2" >>"$T/ui.log"; [[ $(_answer) == yes ]]; }
    ui_input() { printf 'INPUT %s\n%s\n' "$1" "$2" >>"$T/ui.log"; local a; a=$(_answer); [[ $a == "<cancel>" ]] && return 1; [[ -z $a ]] && a=${3:-}; printf '%s' "$a"; }
    ui_password() { printf 'PASSWORD %s\n' "$2" >>"$T/ui.log"; local a; a=$(head -n1 "$T/passwords" 2>/dev/null); [[ -f $T/passwords ]] && sed -i 1d "$T/passwords"; printf '%s' "${a:-correct horse}"; }
    ui_menu()  { shift 2; printf '%s\n' "$@" >>"$T/menu.log"; local a; a=$(_answer); [[ -n $a ]] && printf '%s' "$a"; }
    runuser()  { echo "runuser $*" >>"$T/all.log"; shift 3; "$@"; }
    _answer()  { [[ -f $T/answers ]] || printf '%s\n' "${ANSWERS:-}" >"$T/answers"
                 local a; a=$(head -n1 "$T/answers"); sed -i 1d "$T/answers"; printf '%s' "$a"; }
    run_visible() { shift; "$@"; }
}

# an app "shop" with secrets, a database password, tokens
_secrets() {
    mkdir -p "$DP_APPS_DIR/shop" "$DB_DIR" "$DP_CFD_DIR"
    printf 'APP_REPO=me/shop\nAPP_MODE=private\nAPP_TS_PORT=8443\nAPP_LOCAL_PORT=18000\n' >"$DP_APPS_DIR/shop/app.conf"
    printf '# note\nKEY=envsecret1\nLONG=envsecret123\nODD=a.b*c[1]\\x\nQUOTED="with space"\nN=abc\n' >"$DP_APPS_DIR/shop/.env"
    echo "shop shop dbPassw0rd" >"$DB_CREDS"
    echo "POSTGRES_PASSWORD=superPassw0rd" >"$DB_ENV"
    printf 'TG_TOKEN=12345678:AAAAAAAAAABBBBBBBBBBCCCCCCCCCCDDDDD\nTG_CHAT=123456\n' >"$TG_CONF"
    echo "CF_TOKEN=cfTokenValue" >"$DP_CF_CONF"
    echo "TUNNEL_TOKEN=tunnelTokenValue" >"$DP_CFD_DIR/tunnel.env"
    echo "ABCDEFGHJKLMNPQRSTUVWXYZ23456789" >"$SB_KEY"
}

# ---- the secret filter ---------------------------------------------------------------------
test_mask_hides_every_known_secret() {
    _secrets
    local s
    for s in envsecret1 envsecret123 'a.b*c[1]\x' 'with space' dbPassw0rd superPassw0rd \
             12345678:AAAAAAAAAABBBBBBBBBBCCCCCCCCCCDDDDD cfTokenValue tunnelTokenValue \
             ABCDEFGHJKLMNPQRSTUVWXYZ23456789 ABCD-EFGH-JKLM-NPQR-STUV-WXYZ-2345-6789; do
        assert_eq "x *** y" "$(printf 'x %s y\n' "$s" | wb_mask)" "hides $s"
    done
    assert_eq "abc stays" "$(echo 'abc stays' | wb_mask)" "short values are not secrets"
}
test_mask_hides_secrets_by_shape() {
    assert_eq "postgresql://u:***@h/d" "$(echo 'postgresql://u:p%40w@h/d' | wb_mask)" "password in an address"
    assert_eq "GET /x?token=***&a=1" "$(echo 'GET /x?token=abc123&a=1' | wb_mask)" "token in a query"
    assert_eq "DB_PASSWORD=*** next" "$(echo 'DB_PASSWORD=hunter2 next' | wb_mask)" "password setting"
    assert_eq '{"api_key":"***","b":1}' "$(echo '{"api_key":"zzz","b":1}' | wb_mask)" "json"
    assert_eq "Authorization: Bearer ***" "$(echo 'Authorization: Bearer ey.J_x-1' | wb_mask)" "bearer"
    assert_eq "Failed password for root from 1.2.3.4" "$(echo 'Failed password for root from 1.2.3.4' | wb_mask)" "ssh lines stay readable"
}
test_mask_more_shapes() {
    local in want
    while IFS='~' read -r in want; do
        assert_eq "$want" "$(printf '%s\n' "$in" | wb_mask)" "$in"
    done <<'CASES'
AWS_SECRET_ACCESS_KEY=abc/def+1 x~AWS_SECRET_ACCESS_KEY=*** x
SECRET_KEY='one two' x~SECRET_KEY='***' x
password="my long pass" x~password="***" x
{\"password\":\"hunter2\",\"b\":1}~{\"password\":\"***\",\"b\":1}
DB_PASS=hunter2 x~DB_PASS=*** x
postgres://u:p@ss@h/d~postgres://u:***@h/d
Authorization: Basic dXNlcjpwYXNz~Authorization: Basic ***
COMMAND=/bin/tool --password hunter2 -v~COMMAND=/bin/tool --password *** -v
STATEMENT: ALTER ROLE a PASSWORD 'hunter 2';~STATEMENT: ALTER ROLE a PASSWORD '***';
clone with ghp_0123456789abcdefghijABCDEFGHIJ012345 ok~clone with *** ok
bot12345678:AAH-abcdefghijklmnopqrstuvwxyz_12345/send~bot***/send
up --authkey tskey-auth-kAbC12CNTRL-xyz~up --authkey ***
tokens: 512, PWD=/root ; USER=root~tokens: 512, PWD=/root ; USER=root
Accepted password for yod from 1.2.3.4~Accepted password for yod from 1.2.3.4
password authentication failed for user "app"~password authentication failed for user "app"
CASES
}
test_secret_on_the_cut_is_hidden() {
    _secrets
    tail() { printf '%*s%s\n' 1995 '' envsecret123; }
    local a; a=$(wb_log tool); unset -f tail
    assert_eq "" "$(jq -r '.lines[0]' <<<"$a" | grep -o 'env')" "no half of a secret at the end of a long line"
}
test_mask_without_secrets_passes_text() {
    assert_eq "$(printf 'one\ntwo')" "$(printf 'one\ntwo\n' | wb_mask)" "unchanged"
}
test_dp_mask_longest_value_first() {
    _secrets
    assert_eq "a=*** b=***" "$(echo 'a=envsecret123 b=envsecret1' | dp_mask shop)" "no tail left"
}

# ---- the reader ----------------------------------------------------------------------------
ask() { printf '%s\n' "$1" | wb_read; }
j() { jq -r "$2" <<<"$1"; }

_full_server() {
    _secrets
    ufw_installed() { return 0; }; ufw_active() { return 0; }
    f2b_installed() { return 0; }; f2b_running() { return 0; }
    f2b_jails() { echo sshd; }; f2b_banned() { printf '1.2.3.4\n5.6.7.8\n'; }
    listening_ports() { printf 'tcp 22 public sshd\ntcp 5432 local docker-proxy\n'; }
    _systemctl_reply() {
        case "$*" in
            *--state=failed*)  echo "bad.service loaded failed failed A bad one" ;;
            *list-units*)      printf 'ssh.service loaded active running OpenBSD Secure Shell server\nbad.service loaded failed failed A bad one\n' ;;
            is-enabled*alerts*) return 0 ;;
            is-enabled*)       return 1 ;;
        esac
    }
    _docker_reply() {
        case "$*" in
            "ps -aq"|"ps -a -q") echo 1 ;;
            "ps -a --format {{.Names}}|{{.Ports}}") printf 'sm-shop-frontend-1|127.0.0.1:18000->8080/tcp\nsm-shop-api-1|\nserver-manager-postgres|127.0.0.1:5432->5432/tcp\nold|\n' ;;
            "ps -a --format {{.Names}}") printf 'sm-shop-frontend-1\nold\n' ;;
            "ps --format"*) echo 'open1|0.0.0.0:9999->80/tcp' ;;
            stats*) echo 'sm-shop-frontend-1|1.50%|20MiB / 1GiB' ;;
            inspect*Restarting*) printf '%s\n' \
                "/sm-shop-frontend-1|running|false|0|false|healthy|unless-stopped|sm-shop|frontend|nginx:1" \
                "/sm-shop-api-1|${API:-running|false|0}|false||unless-stopped|sm-shop|backend|shop:1" \
                "/server-manager-postgres|running|false|0|false|healthy|unless-stopped|postgres|postgres|postgres:17" \
                "/old|exited|false|1|false||no|||busybox" ;;
            inspect*Health*) echo healthy ;;
            inspect*project*) echo sm-shop ;;
            "system df"*) echo 'Images|5|3|1.2GB|300MB (25%)' ;;
            "exec -i"*) printf 'shop|8000000|3\n' ;;
            logs*) printf '2026-12-29T01:00:00Z first\n2026-12-29T01:00:01Z key envsecret123\n' ;;
        esac
    }
    _journalctl_reply() { printf 'l1 one\nl2 \033[31m<script>alert(1)</script>\033[0m\nl3 bad \xff byte\n'; }
    touch "$DB_COMPOSE"
    printf '2026-12-27 10:00:00\tshop\tabc1111\tFAILED\tboom envsecret123\n2026-12-28 10:00:00\tshop\tabc1234\tOK\thttps://x.ts.net:8443\n' >"$DP_HISTORY"
    mkdir -p "$T/srv/shop/releases/r-abc1234"; DP_SRV=$T/srv; ln -s r-abc1234 "$T/srv/shop/current"
    echo "2026-12-28 03:30 OK 1 database(s), 2M, Drive: OK" >"$STATE_DIR/db-last-backup"
    printf '1798500000 1798500000\nDisk / is 95%% full\n' >"$AL_STATE/active/disk-_"
    echo 1798510000 >"$AL_STATE/last_run"
    pending_updates_table() { printf 'openssl\t3.0\t3.1\tsecurity\nvim\t9.0\t9.1\t-\n'; }
    selfupdate_latest_version() { echo 9.9.9; }
}

test_every_topic_is_json_on_a_full_server() {
    _full_server
    local t o
    for t in "${WB_TOPICS[@]}"; do
        o=$(ask "$t")
        assert_eq true "$(j "$o" .ok 2>&1)" "$t: $o"
        for s in envsecret dbPassw0rd superPassw0rd cfTokenValue 12345678:AAA; do assert_not_contains "$o" "$s" "$t"; done
    done
}
test_every_topic_is_json_on_an_empty_server() {
    local t
    _dk_have_cmd() { return 1; }
    has_systemd() { return 1; }
    for t in "${WB_TOPICS[@]}"; do assert_eq true "$(ask "$t" | jq -r .ok)" "$t"; done
    assert_eq none "$(ask docker | jq -r .data.state)" "no docker"
    assert_eq none "$(ask databases | jq -r .data.state)" "no database"
}
test_topics_with_docker_stopped() {
    _full_server
    docker_state() { echo stopped; }
    assert_eq stopped "$(ask docker | jq -r .data.state)" "docker"
    assert_eq "stopped unknown" "$(ask apps | jq -r '.data | "\(.docker) \(.apps[0].state)"')" "apps"
    assert_eq stopped "$(ask databases | jq -r .data.state)" "databases"
}
test_reader_refuses_everything_else() {
    _full_server
    local l
    for l in "" "x" "../etc/passwd" "System" "system " "system;id" "log" "log " "log svc:ssh;id" 'log $(id)' \
             "log svc:nosuch" "log ../../etc/shadow" "log web:/etc/shadow" "log ct:--help" "log svc:*" "$(printf 'a%.0s' {1..5000})"; do
        assert_eq '{"ok":false,"error":"unknown"}' "$(ask "$l")" "refuses [${l:0:30}]"
    done
    assert_eq '{"ok":false,"error":"unknown"}' "$(wb_read </dev/null)" "no line at all"
    printf 'nope\nsystem\n' | wb_read >"$T/two"; assert_eq 1 "$(wc -l <"$T/two" | tr -d ' ')" "one line only"
}
test_topic_that_fails_says_so() {
    wb_t_ports() { echo '{"half'; return 0; }
    assert_eq '{"ok":false,"error":"failed"}' "$(ask ports 2>/dev/null)" "broken output"
}
test_services_ports_procs() {
    _full_server
    local o
    o=$(ask services); assert_eq "bad ssh" "$(j "$o" '"\(.data.failed[0]) \(.data.running[0].name)"')" "services"
    assert_eq "OpenBSD Secure Shell server" "$(j "$o" '.data.running[0].desc')" "description"
    o=$(ask ports); assert_eq "22 public true" "$(j "$o" '.data | "\(.items[0].port) \(.items[0].scope) \(.firewall)"')" "ports"
    ps() { printf '1 root 0.5 1.2 2048 python3\n'; }
    o=$(ask procs); assert_eq "python3 0.5 2048" "$(j "$o" '.data.cpu[0] | "\(.name) \(.cpu) \(.rss_kb)"')" "procs"
}
test_docker_and_apps_state() {
    _full_server
    local o
    o=$(ask docker)
    assert_eq "running healthy 1.50% 20MiB Deploy: shop false" "$(j "$o" '.data.containers[] | select(.name == "sm-shop-frontend-1") | "\(.state) \(.health) \(.cpu) \(.mem) \(.owner) \(.down)"')" "container"
    assert_eq "open1 0.0.0.0:9999" "$(j "$o" '.data.open_ports[0] | "\(.container) \(.port | split(" ")[0])"')" "open port"
    o=$(ask apps)
    assert_eq "shop up abc1234 OK" "$(j "$o" '.data.apps[0] | "\(.name) \(.state) \(.sha) \(.last_result)"')" "app up"
    API="exited|false|1"; assert_eq down "$(ask apps | jq -r '.data.apps[0].state')" "crashed part"
    assert_eq true "$(ask docker | jq -r '.data.containers[] | select(.name == "sm-shop-api-1") | .down')" "crashed container"
    docker_mark_stopped sm-shop-api-1
    assert_eq false "$(ask docker | jq -r '.data.containers[] | select(.name == "sm-shop-api-1") | .down')" "stopped on purpose"
}
test_backups_alerts_updates_disks() {
    _full_server
    local o
    o=$(ask backups); assert_eq "2026-12-28 03:30 OK" "$(j "$o" '.data.db | "\(.last_at) \(.last_result)"')" "db backup"
    o=$(ask alerts); assert_eq "1 Disk / is 95% full 1798500000 90" "$(j "$o" '.data | "\(.active | length) \(.active[0].text) \(.active[0].since) \(.disk_pct)"')" "alerts"
    o=$(ask updates); assert_eq "2 1 9.9.9" "$(j "$o" '.data | "\(.pending) \(.security) \(.latest)"')" "updates"
    printf '%s / 100 1000\n' "$(date +%F)" >"$STATE_DIR/disk-history"
    o=$(ask disks); assert_eq "number number" "$(j "$o" '.data.items[0] | "\(.used | type) \(.size | type)"')" "disk"
    assert_eq 100 "$(j "$o" '.data.history[0].used')" "history"
}
test_database_sizes() {
    _full_server
    assert_eq "healthy shop 8000000 3" "$(ask databases | jq -r '.data | "\(.state) \(.items[0].name) \(.items[0].bytes) \(.items[0].conns)"')" "databases"
}
test_log_list_and_reading() {
    _full_server
    echo "deployed with envsecret123" >"$STATE_DIR/deploy-shop.log"
    local o ids; ids=$(ask logs | jq -r '.data[].id')
    for o in errors system kernel boot logins firewall updates tool svc:ssh ct:old app:shop; do assert_contains " $(xargs <<<"$ids") " " $o " "list"; done
    o=$(ask "log svc:ssh")
    assert_eq "true l3" "$(j "$o" '"\(.data.newest_first) \(.data.lines[0][0:2])"')" "newest first"
    assert_eq "l2 <script>alert(1)</script>" "$(j "$o" '.data.lines[1]')" "hostile text is only text, no colours"
    assert_contains "$(cat "$T/journalctl.log")" "-u ssh" "asks for the unit"
    assert_eq "deployed with ***" "$(ask "log app:shop" | jq -r '.data.lines[0]')" "deploy log masked"
    assert_eq "2026-12-29T01:00:01Z key ***" "$(ask "log ct:old" | jq -r '.data.lines[0]')" "container log masked"
    for o in errors system kernel boot logins firewall updates tool; do assert_eq true "$(ask "log $o" | jq -r .ok)" "$o"; done
}
test_security_topic() {
    _full_server
    local o; o=$(ask security)
    assert_eq "true true sshd 2" "$(j "$o" '.data | "\(.firewall.active) \(.fail2ban.running) \(.fail2ban.jails[0].name) \(.fail2ban.jails[0].banned | length)"')" "security"
    assert_true "has the check list" test "$(j "$o" '.data.items | length')" -gt 3
}

# ---- turning on and off --------------------------------------------------------------------
_ready_server() {
    _tailscale_reply() {
        case "$*" in
            "status --json") echo "${TS_JSON:-{\"Self\":{\"DNSName\":\"box.tail1.ts.net.\",\"UserID\":7\},\"User\":{\"7\":{\"LoginName\":\"me@example.com\"\}\}\}}" | sed 's/\\}/}/g' ;;
            "serve status --json") echo "${TS_SERVE:-{\}}" | sed 's/\\}/}/g' ;;
            "serve --bg"*) return "${TS_RC:-0}" ;;
        esac
    }
    ss() { [[ $* == *:19001* && -n ${BUSY:-} ]] && echo LISTEN; return 0; }
    _curl_reply() { printf '%s' "${CURL:-401}"; }
    _systemctl_reply() { [[ $1 == is-enabled ]] && { [[ -f $T/units/server-manager-web.service ]]; return; }; return 0; }
    getent() { [[ $1 == passwd && $2 == server-manager-web ]] && { [[ -f $T/user ]]; return; }; command getent "$@"; }
    _useradd_reply() { touch "$T/user"; }
    _userdel_reply() { rm -f "$T/user"; }
    WB_WAIT=1 WB_HISTORY=$T/history
}
test_turn_on() {
    _ready_server; ANSWERS=yes
    assert_true "turn on" wb_on
    assert_contains "$(cat "$T/ui.log")" "me@example.com" "asks about the account"
    assert_contains "$(cat "$T/ui.log")" "https://box.tail1.ts.net:9001" "shows the address"
    assert_contains "$(cat "$T/tailscale.log")" "serve --bg --https=9001 http://127.0.0.1:19001" "served"
    assert_eq "600" "$(stat -c %a "$CONF_DIR/web.conf")" "settings are private"
    local u; u=$(cat "$T"/units/*)
    assert_contains "$u" "User=server-manager-web" "own user"
    assert_contains "$u" "SocketMode=0600" "socket is private"
    assert_contains "$u" "--web-read" "reader"
    assert_contains "$u" "CollectMode=inactive-or-failed" "a failed read is not a failed service"
    assert_contains "$u" "ReadWritePaths=-/run/ufw.lock" "ufw can tell its state"
    assert_true "is on" wb_enabled
}
test_turn_on_says_no() {
    _ready_server; ANSWERS=no
    assert_false "not turned on" wb_on
    assert_eq "" "$(ls "$T/units")" "nothing made"
}
test_turn_on_failures_leave_nothing() {
    _ready_server
    local w
    for w in health serve port; do
        rm -f "$T/answers"; : >"$T/ui.log"; ANSWERS=yes CURL=401 TS_RC=0 TS_SERVE=""
        case $w in health) CURL=000 ;; serve) TS_RC=1 ;; port) TS_SERVE='{"TCP":{"9001":{"HTTPS":true}}}' ;; esac
        assert_false "$w" wb_on
        assert_eq "" "$(ls "$T/units")" "$w: no units left"
        assert_false "$w: no settings left" test -f "$CONF_DIR/web.conf"
        assert_false "$w: no user left" test -f "$T/user"
        assert_contains "$(cat "$T/ui.log")" "MSG Website" "$w: says why"
    done
    assert_contains "$(cat "$T/ui.log")" "9001" "names the port"
}
test_turn_on_needs() {
    _ready_server
    has_systemd() { return 1; }; assert_false "systemd" wb_on
    has_systemd() { return 0; }
    dp_ts_dnsname() { return 1; }; assert_false "tailscale" wb_on
    assert_contains "$(cat "$T/ui.log")" "Deploy > Tailscale" "says where"
}
test_app_owns_the_port() {
    _ready_server; _secrets; sed -i 's/8443/9001/' "$DP_APPS_DIR/shop/app.conf"; ANSWERS=yes
    assert_false "an app has 9001" wb_on
    assert_contains "$(cat "$T/ui.log")" "shop" "names the app"
}
test_tagged_server_asks_for_the_account() {
    _ready_server; ANSWERS=$'you@example.com\nyes'
    TS_JSON='{"Self":{"DNSName":"box.tail1.ts.net.","UserID":9},"User":{"9":{"LoginName":"tagged-devices"}}}'
    assert_true "on" wb_on
    assert_contains "$(cat "$CONF_DIR/web.conf")" "WB_OWNER=you@example.com" "typed account"
}
test_busy_local_port_is_skipped() {
    _ready_server; ANSWERS=yes BUSY=1; wb_on
    assert_contains "$(cat "$CONF_DIR/web.conf")" "WB_LOCAL_PORT=19002" "next port"
}
test_turn_off() {
    _ready_server; ANSWERS=yes; wb_on; mkdir -p "$WB_HISTORY"
    assert_true "off" wb_off
    assert_eq "" "$(ls "$T/units")" "units gone"
    assert_contains "$(cat "$T/tailscale.log")" "serve --https=9001 off" "not served"
    assert_false "settings gone" test -f "$CONF_DIR/web.conf"
    assert_true "history kept" test -d "$WB_HISTORY"
    rm -f "$T/answers"; wb_on; wb_off yes
    assert_false "history deleted" test -d "$WB_HISTORY"
}
test_ports_are_not_given_to_apps() {
    _ready_server; ANSWERS=yes; wb_on
    assert_eq 19002 "$(dp_free_port 19001)" "local port"
    assert_eq 9002 "$(dp_free_port 9001)" "tailscale port"
}
test_update_restarts_once() {
    _ready_server; ANSWERS=yes; wb_on; : >"$T/systemctl.log"
    wb_after_update; assert_not_contains "$(cat "$T/systemctl.log")" "restart" "same version"
    VERSION=9.0.0; wb_after_update; assert_contains "$(cat "$T/systemctl.log")" "restart server-manager-web.service" "new version"
    : >"$T/systemctl.log"; wb_after_update; assert_not_contains "$(cat "$T/systemctl.log")" "restart" "once"
}
test_nothing_to_do_when_off() {
    _ready_server; wb_after_update; wb_before_rollback "$T/old"
    assert_not_contains "$(cat "$T/systemctl.log")" "restart" "off stays off"
}
_session() { python3 -c 'import sys; sys.path.insert(0, "/src/lib/modules/87-website"); import server as s; s.Sessions(sys.argv[1]).make(sys.argv[2], "100.1.1.1")' "$WB_HISTORY/sessions" "$1"; }
test_password_is_kept_as_a_hash() {
    _ready_server; ANSWERS=$'yes\nchalee'; wb_on
    local c; c=$(cat "$CONF_DIR/web.conf")
    assert_contains "$c" "WB_LOGIN=chalee" "user name"
    assert_contains "$c" "WB_PASS=scrypt:" "hash"
    assert_not_contains "$c$(cat "$LOG_FILE" "$T/all.log" "$T/ui.log")" "correct horse" "the password is nowhere"
    wb_load; assert_true "read back" wb_has_login
}
test_password_rules() {
    _ready_server; ANSWERS=$'bad name\nok.name'; printf 'short\nlong enough 1\nother one 22\nlong enough 1\nlong enough 1\n' >"$T/passwords"
    assert_true "in the end" wb_ask_login
    assert_eq ok.name "$WB_LOGIN" "name"
    local u; u=$(cat "$T/ui.log")
    assert_contains "$u" "letters, numbers" "bad name"; assert_contains "$u" "8 to 200" "short"; assert_contains "$u" "not the same" "typo"
}
test_no_password_no_website() {
    _ready_server; ANSWERS=yes; ui_password() { return 1; }
    assert_false "cancelled" wb_on; assert_eq "" "$(ls "$T/units")" "nothing made"
}
test_change_login_logs_everyone_out() {
    _ready_server; ANSWERS=yes; wb_on; _session iPhone; local old; old=$(grep WB_PASS "$CONF_DIR/web.conf")
    : >"$T/systemctl.log"; wb_change_login
    assert_eq "" "$(wb_sessions list)" "logged out"
    assert_false "new hash" grep -qxF "$old" "$CONF_DIR/web.conf"
    assert_contains "$(cat "$T/systemctl.log")" "restart" "takes effect"
}
test_log_out_one_device() {
    _ready_server; ANSWERS=yes; wb_on; _session iPhone; _session Mac
    local id; id=$(wb_sessions list | awk -F'\t' '$4 == "iPhone" {print $1}')
    printf '%s\nno\n%s\nyes\n\n' "$id" "$id" >"$T/answers"; wb_sessions_menu
    assert_contains "$(cat "$T/menu.log")" "iPhone  100.1.1.1  used " "shows the device"
    assert_eq Mac "$(wb_sessions list | cut -f4)" "only that one"
    printf 'all\nyes\n' >"$T/answers"; wb_sessions_menu
    assert_eq "" "$(wb_sessions list)" "all"
    assert_contains "$(tail -2 "$T/ui.log")" "No device" "says so"
    assert_contains "$(cat "$T/all.log")" "runuser -u server-manager-web" "not as root"
}
test_turn_off_logs_everyone_out() {
    _ready_server; ANSWERS=yes; wb_on; _session iPhone; wb_off
    assert_false "sessions gone" test -e "$WB_HISTORY/sessions"
}
test_update_from_a_version_without_a_password() {
    _ready_server; ANSWERS=yes; wb_on; sed -i '/WB_LOGIN\|WB_PASS/d' "$CONF_DIR/web.conf"; : >"$T/ui.log"
    VERSION=9.0.0; wb_after_update
    assert_contains "$(cat "$T/ui.log")" "Website > User name and password" "says what to do"
}
test_rollback_to_a_version_without_it() {
    _ready_server; ANSWERS=yes; wb_on
    mkdir -p "$T/old/lib/modules/87-website"; cp "$BASE_DIR/lib/modules/87-website/config.sh" "$T/old/lib/modules/87-website/"
    wb_before_rollback "$T/old"; assert_true "kept when it has the password too" wb_enabled
    echo WB_PORT >"$T/old/lib/modules/87-website/config.sh"; wb_before_rollback "$T/old"; assert_false "off: it would open without a password" wb_enabled
    rm "$T/answers"; wb_on; wb_before_rollback "$T/older"; assert_false "off" wb_enabled
    assert_contains "$(tail -5 "$T/ui.log")" "website" "says so"
}
test_restore_todo_names_the_website() {
    assert_not_contains "$(sb_todo_text "")" "Website" "not used"
    echo WB_PORT=9001 >"$CONF_DIR/web.conf"
    assert_contains "$(sb_todo_text "")" "Website > Turn on" "to do"
}
test_drive_backups_on_the_page() {
    db_drive_ready() { return 0; }; timeout() { return 0; }; db_load
    db_rclone() { [[ $* == *"lsf -R"* ]] && printf '%s\n' 'shop_2026-12-01_0300.dump|7' 'shop-web/shop-web-2026-12-30-03-00-00.dump|9' '_roles/_roles-2026-12-30-03-00-00.sql|2'; return 0; }
    assert_eq "shop-web-2026-12-30-03-00-00.dump 9,shop_2026-12-01_0300.dump 7" \
        "$(wb_t_drive | jq -r '.db | map("\(.name) \(.bytes)") | join(",")')" "old and new names, newest first"
}
test_change_account() {
    _ready_server; ANSWERS=yes; wb_on; rm "$T/answers"; ANSWERS=$'bad name\n'; wb_account
    assert_contains "$(cat "$CONF_DIR/web.conf")" "WB_OWNER=me@example.com" "bad name refused"
    rm "$T/answers"; ANSWERS=$'new@example.com\n'; wb_account
    assert_contains "$(cat "$CONF_DIR/web.conf")" "WB_OWNER=new@example.com" "changed"
    assert_contains "$(tail -1 "$T/systemctl.log")" "restart" "takes effect"
}

run_tests "${1:-}"
