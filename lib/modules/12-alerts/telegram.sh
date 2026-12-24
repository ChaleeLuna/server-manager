# shellcheck shell=bash
# =============================================================================
#  12-alerts/telegram.sh - Telegram Bot API: config, send, find chat id
#  The bot token is a password: it is stored root-only (600) and passed to curl
#  through a file descriptor, never on the command line (where `ps` shows it).
# =============================================================================

CONF_DIR=/etc/server-manager
TG_CONF="$CONF_DIR/telegram.conf"
TG_TOKEN="" TG_CHAT=""

tg_valid_token() { [[ $1 =~ ^[0-9]{5,15}:[A-Za-z0-9_-]{30,60}$ ]]; }
tg_valid_chat()  { [[ $1 =~ ^-?[0-9]{3,20}$ || $1 =~ ^@[A-Za-z0-9_]{5,40}$ ]]; }

tg_load() {
    TG_TOKEN="" TG_CHAT=""
    [[ -f $TG_CONF ]] || return 1
    local k v
    while IFS='=' read -r k v; do
        case $k in
            TG_TOKEN) tg_valid_token "$v" && TG_TOKEN=$v ;;
            TG_CHAT)  tg_valid_chat "$v" && TG_CHAT=$v ;;
        esac
    done <"$TG_CONF"
    [[ -n $TG_TOKEN && -n $TG_CHAT ]]
}

tg_save() { # token chat
    mkdir -p "$CONF_DIR"; chmod 700 "$CONF_DIR"
    ( umask 077; printf 'TG_TOKEN=%s\nTG_CHAT=%s\n' "$1" "$2" >"$TG_CONF" )
    chmod 600 "$TG_CONF"
}

# tg_api <method> [curl args...]  -> JSON reply on stdout
tg_api() {
    local method="$1"; shift
    curl -sS --max-time 20 -K /dev/fd/3 "$@" 3<<<"url = \"https://api.telegram.org/bot${TG_TOKEN}/${method}\""
}

tg_html() { sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }

# tg_send <html text>   (text must already be escaped where needed)
tg_send() {
    [[ -n $TG_TOKEN && -n $TG_CHAT ]] || tg_load || return 1
    local reply
    reply=$(printf '%s' "${1:0:4000}" | tg_api sendMessage \
        --data-urlencode "chat_id=$TG_CHAT" --data-urlencode "parse_mode=HTML" \
        --data-urlencode "disable_web_page_preview=true" --data-urlencode "text@-")
    if [[ $reply == *'"ok":true'* ]]; then return 0; fi
    TG_LAST_ERROR=$(grep -oE '"description":"[^"]*"' <<<"$reply" | cut -d'"' -f4)
    TG_LAST_ERROR=${TG_LAST_ERROR:-${reply:-no reply (no internet?)}}
    log "FAIL telegram send: $TG_LAST_ERROR"
    return 1
}

# Bot username for a token, or empty
tg_bot_name() { tg_api getMe | grep -oE '"username":"[^"]+"' | head -n1 | cut -d'"' -f4; }

# "<chat id> <name>" of chats that wrote to the bot recently (newest last)
tg_find_chats() {
    tg_api getUpdates | tr '{' '\n' | awk '
        /^"id":-?[0-9]+,/ && prev ~ /"chat":$/ {
            id = $0; sub(/^"id":/, "", id); sub(/,.*/, "", id)
            name = $0
            if (match(name, /"title":"[^"]*"/))           name = substr(name, RSTART + 9, RLENGTH - 10)
            else if (match(name, /"first_name":"[^"]*"/)) name = substr(name, RSTART + 14, RLENGTH - 15)
            else name = "?"
            if (!(id in seen)) { seen[id] = 1; order[++n] = id; names[id] = name }
        }
        { prev = $0 }
        END { for (i = 1; i <= n; i++) print order[i], names[order[i]] }'
}
