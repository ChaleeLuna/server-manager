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
test_mask_without_secrets_passes_text() {
    assert_eq "$(printf 'one\ntwo')" "$(printf 'one\ntwo\n' | wb_mask)" "unchanged"
}
test_dp_mask_longest_value_first() {
    _secrets
    assert_eq "a=*** b=***" "$(echo 'a=envsecret123 b=envsecret1' | dp_mask shop)" "no tail left"
}

run_tests "${1:-}"
