# shellcheck shell=bash
# =============================================================================
#  47-deploy/env.sh - the variables in an app's .env: list, add, change, delete.
#  Comments, order and the other lines stay as they are.
# =============================================================================

# For each line sets own[NR] = the variable it belongs to (a quoted value may have
# several lines), and per variable: last line, value, several lines or not.
_DP_ENV_AWK='
function closing(s, q,   i, c) {
    for (i = 1; i <= length(s); i++) { c = substr(s, i, 1); if (c == "\\" && q == "\"") { i++; continue } if (c == q) return i }
    return 0
}
{ line[NR] = $0; l = $0; sub(/\r$/, "", l) }
q != "" { own[NR] = k; j = closing(l, q); if (j) q = ""; next }
l ~ /^[ \t]*(#|$)/ { next }
{
    sub(/^[ \t]*(export[ \t]+)?/, "", l); i = index(l, "="); if (!i) next
    k = substr(l, 1, i - 1); sub(/[ \t]+$/, "", k); if (k !~ /^[A-Za-z_][A-Za-z0-9_]*$/) next
    if (!(k in last)) order[++n] = k
    own[NR] = k; last[k] = NR; many[k] = 0
    v = substr(l, i + 1); sub(/^[ \t]+/, "", v); c = substr(v, 1, 1)
    if (c == "\"" || c == "\047") {
        v = substr(v, 2); j = closing(v, c)
        if (j) v = substr(v, 1, j - 1); else { q = c; many[k] = 1 }
    } else { sub(/^#.*$/, "", v); sub(/[ \t]+#.*$/, "", v); sub(/[ \t]+$/, "", v) }
    val[k] = v
}'

dp_valid_env_key() { [[ $1 =~ ^[A-Za-z_][A-Za-z0-9_]{0,99}$ ]]; }

# dp_env_list <file>  - "<name>\t<what is set, without the value>" per variable
dp_env_list() {
    [[ -f $1 ]] || return 0
    awk "$_DP_ENV_AWK"'
        END { for (i = 1; i <= n; i++) { k = order[i]; m = length(val[k])
              print k "\t" (many[k] ? "several lines" : m == 0 ? "empty" : m == 1 ? "1 character" : m " characters") } }' "$1"
}

# dp_env_get <file> <name>  - the value as it is written (1 = has several lines)
dp_env_get() { K=$2 awk "$_DP_ENV_AWK"' END { k = ENVIRON["K"]; if (many[k]) exit 1; print val[k] }' "$1"; }

# _dp_env_quote <value>  - as it must stand in .env, so that Docker Compose reads the same
# value ($ and # would change it). 1 = no quoting works for it.
_dp_env_quote() {
    local plain='^[A-Za-z0-9_./:@%+,=~?&*-]*$'
    if [[ $1 =~ $plain ]]; then printf '%s' "$1"
    elif [[ $1 != *\'* && $1 != *\\ ]]; then printf "'%s'" "$1"
    elif [[ $1 != *[\"\\\$\`]* ]]; then printf '"%s"' "$1"
    else return 1; fi
}

# _dp_env_write <file>  - stdin becomes the file, in one step and always private
_dp_env_write() {
    local tmp; tmp=$(mktemp "$1.XXXXXX") || return 1
    if cat >"$tmp" && chmod 600 "$tmp" && mv -f -- "$tmp" "$1"; then return 0; fi
    rm -f -- "$tmp"; return 1
}

# dp_env_set <file> <name> <value>  - in its old place, or at the end. 1 = nothing changed
dp_env_set() {
    local new v; dp_valid_env_key "$2" && v=$(_dp_env_quote "$3") || return 1
    new=$(K=$2 V="$2=$v" awk "$_DP_ENV_AWK"'
        END { k = ENVIRON["K"]; at = (k in last) ? last[k] : 0
              for (i = 1; i <= NR; i++) if (i == at) print ENVIRON["V"]; else if (own[i] != k) print line[i]
              if (!at) print ENVIRON["V"] }' "$1") || return 1
    printf '%s\n' "$new" | _dp_env_write "$1"
}

# dp_env_del <file> <name>
dp_env_del() {
    local new
    new=$(K=$2 awk "$_DP_ENV_AWK"' END { for (i = 1; i <= NR; i++) if (own[i] != ENVIRON["K"]) print line[i] }' "$1") || return 1
    printf '%s' "${new:+$new$'\n'}" | _dp_env_write "$1"
}

# dp_env_sync <.env.example of a release> <.env>  - adds the variables only the example has, at
# the end; nothing that is in .env changes. A secret or a placeholder of the example is known
# to everyone who sees the repo, so it is added without its value. 1 = could not save
dp_env_sync() {
    local have new old=""
    [[ -f $1 && ! -L $1 ]] || return 0               # a link could point at another app's secrets
    if [[ -f $2 ]]; then
        old=$(cat -- "$2") || return 1
        # a quote that is never closed would swallow what is added: leave that file alone
        have=$(awk "$_DP_ENV_AWK"' END { if (q != "") exit 1; for (i = 1; i <= n; i++) print order[i] }' "$2") || return 0
    fi
    new=$(HAVE=$have awk "$_DP_ENV_AWK"'
        function hidden(k, v) {
            k = toupper(k); v = tolower(v)
            return k ~ /(SECRET|PASSWORD|PASSWD|PASS|PWD|TOKEN|KEY|SALT|CREDENTIALS?|DSN)[0-9]*$/ ||
                v ~ /change[-_ ]?(me|this)|replace[-_ ]?(me|this|with)|placeholder|^your[-_ ]|^<.*>$|^xxx+$/ ||
                v ~ /:\/\/[^\/@ ]*:[^\/@ ]*@/
        }
        END {
            m = split(ENVIRON["HAVE"], h, "\n"); for (i = 1; i <= m; i++) skip[h[i]] = 1
            for (i = 1; i <= n; i++) {
                k = order[i]
                if (k in skip || k ~ /^(COMPOSE_|DOCKER_(HOST|CONTEXT|CONFIG|TLS|CERT))/) continue   # those steer docker itself
                if (hidden(k, val[k]) || (q != "" && own[NR] == k)) { print k "="; continue }
                for (j = last[k]; j <= NR && own[j] == k; j++) { sub(/\r$/, "", line[j]); print line[j] }
            }
        }' "$1") || return 1
    [[ -n $new ]] || return 0
    mkdir -p "$(dirname "$2")" && printf '%s\n' "${old:+$old$'\n'}$new" | _dp_env_write "$2"
}

# dp_env_waiting <app>  - the running release has another .env than the one kept here
dp_env_waiting() {
    local cur f; f="$(dp_app_dir "$1")/.env"
    cur=$(APP_NAME=$1 dp_current); [[ -n $cur && -f $f ]] || return 1
    ! cmp -s "$f" "$(APP_NAME=$1 dp_rel_dir)/$cur/.env"
}

# _dp_env_ask <file> <name>  - asks for the value and saves it
_dp_env_ask() {
    local v
    while :; do
        v=$(ui_input "$2" "New value for $2 (no quotes needed around it):") || return 1
        v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"         # spaces from copying
        if [[ -z $v ]]; then ui_yesno "$2" "Save $2 without a value?" || return 1; fi
        _dp_env_quote "$v" >/dev/null && break
        ui_msg "$2" "This value mixes quotes with \\ or \$ and cannot be saved here.
Use: Edit the whole file."
    done
    dp_env_set "$1" "$2" "$v" || { ui_msg "$2" "Could not save it: is the disk full?"; return 1; }
    log "deploy: .env of $APP_NAME: $2 saved"
}

_dp_env_add() {
    local k
    while :; do
        k=$(ui_input "Add a variable" "Name, e.g. SMTP_HOST:") || return 1
        [[ -n $k ]] || return 1
        if ! dp_valid_env_key "$k"; then ui_msg "Add a variable" "Use letters, digits and _, not starting with a digit."
        elif dp_env_list "$1" | cut -f1 | grep -qxF -- "$k"; then ui_msg "Add a variable" "$k is already there. Choose it in the list to change it."
        else break; fi
    done
    _dp_env_ask "$1" "$k"
}

_dp_env_one() { # file name
    local c
    c=$(UI_NOTAGS=1 ui_menu "$2" "Variable of $APP_NAME" \
        change "Change - type a new value" \
        show   "Show - the value on this screen" \
        delete "Delete - remove it from .env") || return
    case $c in
        change) _dp_env_ask "$1" "$2" ;;
        show)   { dp_env_get "$1" "$2" || echo "It has several lines. Use: Edit the whole file."; } | ui_text "$2" ;;
        delete) ui_yesno "$2" "Delete $2 from the .env of $APP_NAME?$([[ $2 == DATABASE_URL && -n $APP_DB ]] && echo "
It holds the address and password of database $APP_DB.")" &&
                    dp_env_del "$1" "$2" && log "deploy: .env of $APP_NAME: $2 deleted" ;;
    esac
}

dp_env_menu() {
    local app=$1 f before c k what items
    dp_app_load "$app" || return 1
    f="$(dp_app_dir "$app")/.env"
    ( umask 077; touch "$f" ); chmod 600 "$f"
    before=$(cksum <"$f")
    while :; do
        items=()
        while IFS=$'\t' read -r k what; do [[ -n $k ]] && items+=("v:$k" "$k  ($what)"); done < <(dp_env_list "$f")
        c=$(UI_NOTAGS=1 ui_menu "Edit .env: $app" "Kept on this server only. Choose a variable to change it.$(dp_env_waiting "$app" && echo "
Changed since the last deploy: the app still runs with the old values.")" \
            add  "Add a variable" \
            file "Edit the whole file - in a text editor" \
            "${items[@]}") || break
        case $c in
            add)  _dp_env_add "$f" ;;
            file) dp_edit_env "$app" ;;
            v:*)  _dp_env_one "$f" "${c#v:}" ;;
        esac
    done
    [[ $(cksum <"$f") != "$before" ]] || return 0
    if [[ -z $(dp_current) ]]; then ui_msg "Edit .env" "Saved. The first deploy of $app will use it."; return 0; fi
    ui_yesno "Edit .env" "Saved. $app uses the new values after a deploy. Deploy it now?" &&
        run_visible "Deploy $app" dp_deploy "$app"
}
