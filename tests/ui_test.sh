#!/usr/bin/env bash
# Tests for lib/ui.sh menus (UI_NOTAGS) and a static check of every menu's text
# - run with tests/run.sh (Docker)
# shellcheck disable=SC2030,SC2031
source /src/tests/assert.sh

setup_env() {
    T=$(mktemp -d)
    # shellcheck disable=SC1091
    source /src/lib/core.sh
    # shellcheck disable=SC1091
    source /src/lib/ui.sh
    TMP_FILE=$(mktemp)
    term_size() { H=22; W=76; COLS=80; }
    backtitle() { echo bt; }
}

# whiptail / dialog stand-in: records its arguments, "chooses" $REPLY_TAG
_record() { printf '%s\n' "$@" >"$T/args"; echo "${REPLY_TAG:-a}" >&2; }

# notags_titles <file>  - titles of the menus in <file> that hide their tags
notags_titles() {
    grep -E 'UI_NOTAGS=1 ui_(menu|checklist) "' "$1" |
        sed -E 's/.*UI_NOTAGS=1 ui_(menu|checklist) "(([^"\\]|\\.)*)".*/\2/'
}

# assert_notags <file> <title>...  - each title is a menu in <file> with hidden tags
assert_notags() {
    local f="$1" t have; shift
    have=$(notags_titles "$f")
    for t in "$@"; do
        grep -qxF -- "$t" <<<"$have" || _fail "$f: menu \"$t\" does not hide its tags"
    done
}

# notag_long_descriptions <dir>  - prints "file:line: <len> <text>" for every item of
# a UI_NOTAGS=1 menu whose text is over 62 characters (live values count as 8)
notag_long_descriptions() {
    local f
    while IFS= read -r f; do
        awk -v f="$f" '
        function shown(s,   out) {
            gsub(/\\"/, "\"", s)
            while (match(s, /\$\([^()]*\)/)) s = substr(s, 1, RSTART-1) "xxxxxxxx" substr(s, RSTART+RLENGTH)
            while (match(s, /\$\{[^}]*\}/)) s = substr(s, 1, RSTART-1) "xxxxxxxx" substr(s, RSTART+RLENGTH)
            while (match(s, /\$[A-Za-z_][A-Za-z0-9_]*/)) s = substr(s, 1, RSTART-1) "xxxxxxxx" substr(s, RSTART+RLENGTH)
            return s
        }
        /UI_NOTAGS=1 ui_(menu|checklist) "/ { inm = 1; n = 0; next }
        /ui_(menu|checklist) "/ { inm = 0 }
        inm {
            if (++n > 80) { inm = 0; next }
            item = 0
            if (match($0, /^[ \t]+[A-Za-z0-9_.@\/:+-]+[ \t]+"([^"\\]|\\.)*"/)) {
                item = 1
                s = substr($0, RSTART, RLENGTH); sub(/^[ \t]+[^ \t]+[ \t]+"/, "", s); sub(/"$/, "", s)
                d = shown(s)
                if (length(d) > 62) printf "%s:%d: %d %s\n", f, NR, length(d), s
            }
            # the call ends at its last item, or at ") ||" - a header line may end in ")"
            if ($0 !~ /\\[ \t]*$/ && (item || $0 ~ /\)[ \t]*(\|\||;)/)) inm = 0
        }' "$f"
    done < <(find "$1" -name '*.sh' | sort)
}

test_whiptail_gets_notags() {
    UI=whiptail; whiptail() { _record "$@"; }
    UI_NOTAGS=1 ui_menu "T" "text" a "Alpha - first" b "Beta - second" >/dev/null 2>&1
    assert_true "--notags passed" grep -qx -- '--notags' "$T/args"
}
test_tags_shown_by_default() {
    UI=whiptail; whiptail() { _record "$@"; }
    ui_menu "T" "text" a "Alpha" >/dev/null 2>&1
    assert_false "no --notags" grep -qx -- '--notags' "$T/args"
}
test_checklist_notags() {
    UI=whiptail; whiptail() { _record "$@"; }
    UI_NOTAGS=1 ui_checklist "T" "text" a "Alpha" ON >/dev/null 2>&1
    assert_true "--notags passed" grep -qx -- '--notags' "$T/args"
}
test_dialog_gets_no_tags() {
    UI=dialog; dialog() { _record "$@"; }
    UI_NOTAGS=1 ui_menu "T" "text" a "Alpha" >/dev/null 2>&1
    assert_true "--no-tags passed" grep -qx -- '--no-tags' "$T/args"
}
test_notags_62_chars_not_cut() {
    UI=whiptail; whiptail() { _record "$@"; }
    local d="Check now - list which updates are waiting (installs nothing)!"
    assert_eq 62 "${#d}" "test text length"
    UI_NOTAGS=1 ui_menu "T" "text" checkforupdatesnow "$d" >/dev/null 2>&1
    assert_true "full text kept" grep -qxF -- "$d" "$T/args"
}
test_plain_notags_returns_tag() {
    UI=plain
    local out; out=$(UI_NOTAGS=1 ui_menu "T" "text" check "Check now - look" auto "Auto - on/off" 2>"$T/screen" <<<"2")
    assert_eq "auto" "$out" "returned tag"
    assert_false "tag not printed" grep -q ' auto ' "$T/screen"
    assert_true "description printed" grep -q '2) Auto - on/off' "$T/screen"
}
test_plain_checklist_notags() {
    UI=plain
    local out; out=$(UI_NOTAGS=1 ui_checklist "T" "text" cpu "CPU alert" OFF disk "Disk alert" ON 2>"$T/screen" <<<"1")
    assert_eq $'cpu\ndisk' "$out" "selected tags"
    assert_true "no tag shown" grep -q '1) \[ \] CPU alert' "$T/screen"
}
test_notag_descriptions_fit() {
    local bad; bad=$(notag_long_descriptions /src/lib)
    assert_eq "" "$bad" "descriptions over 62 chars"
}
test_long_description_is_caught() {
    mkdir -p "$T/lib"
    printf '%s\n' 'c=$(UI_NOTAGS=1 ui_menu "X" "head" \' \
        '    a  "Short one" \' \
        '    b  "This text is far too long to fit in a menu line at eighty columns wide" \' \
        '    c  "Live $(some_value) value" ) || return' \
        'd=$(ui_menu "Y" "h" z "This text is far too long but this menu keeps its tags anyway, ok") || return' >"$T/lib/m.sh"
    local out; out=$(notag_long_descriptions "$T/lib")
    assert_contains "$out" "m.sh:3:" "long item found"
    assert_eq 1 "$(grep -c . <<<"$out")" "only the long item of the hidden-tag menu"
}
test_checker_reads_past_header_ending_in_paren() {
    mkdir -p "$T/lib"
    printf '%s\n' 'c=$(UI_NOTAGS=1 ui_menu "X" "Load $(load15)' \
        'Disk $(df_pct)' \
        'Third header line" \' \
        '    a  "This text is far too long to fit in a menu line at eighty columns wide" \' \
        '    b  "Short") || return' >"$T/lib/m.sh"
    assert_contains "$(notag_long_descriptions "$T/lib")" "m.sh:4:" "item after a header ending in )"
}

test_notags_monitor_network_alerts() {
    assert_notags /src/lib/modules/10-monitor/module.sh "Live Status"
    assert_notags /src/lib/modules/10-monitor/services.sh "Services" 'Service: $u'
    assert_notags /src/lib/modules/15-network/module.sh "Network"
    assert_notags /src/lib/modules/15-network/network.sh "DNS servers" "Speed test"
    assert_notags /src/lib/modules/12-alerts/module.sh "Alerts" "Choose alerts" "Alert limits" "Restore test"
}

test_notags_users() {
    assert_notags /src/lib/modules/20-users/module.sh "User Management"
    assert_notags /src/lib/modules/20-users/users.sh 'Password for $1' "Add user (4/4): admin rights" "Delete '\$u'" 'Edit: $u'
    assert_notags /src/lib/modules/20-users/access.sh "Access control"
    assert_notags /src/lib/modules/20-users/groups.sh "Groups"
    assert_notags /src/lib/modules/20-users/perms.sh "Permissions" 'sudo: $u' "ACL"
    assert_notags /src/lib/modules/20-users/root.sh "Root account" "Enable root"
    assert_notags /src/lib/modules/20-users/help.sh "Help"
    assert_notags /src/lib/shared/sshkeys.sh 'SSH keys: $u'
}

test_notags_security_ssh() {
    assert_notags /src/lib/modules/30-security/module.sh "Security"
    assert_notags /src/lib/modules/30-security/audit.sh "Security audit"
    assert_notags /src/lib/modules/30-security/firewall.sh "Firewall (UFW)" 'Firewall: $action' "Block IP addresses"
    assert_notags /src/lib/modules/30-security/fail2ban.sh "fail2ban"
    assert_notags /src/lib/modules/40-ssh/module.sh "SSH Manager"
    assert_notags /src/lib/modules/40-ssh/ssh.sh "SSH port change" "Root login over SSH"
}

test_notags_rest() {
    local m=/src/lib/modules
    assert_notags $m/50-logs/module.sh "Log Viewer"
    assert_notags $m/50-logs/logs.sh "Access log" "Follow live"
    assert_notags $m/60-disk/module.sh "Disk Manager"
    assert_notags $m/60-disk/disk.sh "File"
    assert_notags $m/60-disk/cleanup.sh "Free disk space"
    assert_notags $m/70-ram/module.sh "RAM Manager"
    assert_notags $m/70-ram/ram.sh "Memory limits"
    assert_notags $m/70-ram/swap.sh "Swap" "Swap size" "Swappiness"
    assert_notags $m/80-optimize/module.sh "Optimization"
    assert_notags $m/80-optimize/check.sh "Optimization check"
    assert_notags $m/85-system/module.sh "Server Settings"
    assert_notags $m/85-system/system.sh "Timezone" "Date & time" "Language (locale)" "Power"
    assert_notags $m/90-update/module.sh "Updates"
    assert_notags /src/lib/shared/packages.sh "Reboot"
}

# shown_names <dir>  - every name an admin can see: menu titles and item names
# (the part of an item's text before " - "), lower case, one per line
shown_names() {
    local d="$1"
    {
        grep -rhoE 'ui_(menu|checklist) "[^"]+"' "$d" | sed -E 's/^ui_[a-z]+ "//; s/"$//'
        grep -rhoE 'register_module +[^ ]+ +"[^"]+"' "$d" | sed -E 's/.*"(.*)"/\1/'
        grep -rhE '^[[:space:]]+[A-Za-z0-9_.@/:+-]+[[:space:]]+"[A-Za-z]' "$d" | grep -vE '^[[:space:]]+(echo|printf|log)[[:space:]]' |
            sed -E 's/^[[:space:]]+[^[:space:]]+[[:space:]]+"([^"]*)".*/\1/; s/ - .*//'
        grep -rhoE '(audit|chk|back)=\(?[a-z]* ?"[A-Z][^"]*"' "$d" | sed -E 's/.*"([^"]*)"/\1/; s/ - .*//'
    } | sed -E 's/ \([^)]*\)$//' | tr 'A-Z' 'a-z' | sort -u          # "Failed services ($nf)" -> "failed services"
}

# stale_breadcrumbs <dir>  - "Menu > Item" references whose Item no screen shows
stale_breadcrumbs() {
    local names line seg prev n ok
    names=$(shown_names "$1")
    { grep -rhoE '[A-Z][A-Za-z&() ]*( > [A-Za-z][A-Za-z0-9&()/, -]*)+' "$1"
      # "use 'Item'" also names an item (as "Menu > Item")
      grep -rhoE "[Uu]se '[A-Z][^']*'" "$1" | sed -E "s/^[Uu]se '(.*)'$/Menu > \\1/"; } | sort -u |
    while IFS= read -r line; do
        prev=""
        while IFS= read -r seg; do
            seg=$(sed -E 's/  .*//; s/ - .*//; s/[[:space:]).-]+$//' <<<"$seg" | tr 'A-Z' 'a-z')
            if [[ -n $prev ]]; then
                ok=""
                while IFS= read -r n; do
                    [[ -z $n ]] && continue
                    if [[ $seg == "$n"* ]]; then ok=1; break; fi        # starts with a shown name
                done <<<"$names"
                [[ -n $ok ]] || echo "$line  -> '$seg'"
            fi
            prev=$seg
        done < <(sed 's/ > /\n/g' <<<"$line")
    done
}

test_breadcrumbs_match_items() {
    assert_eq "" "$(stale_breadcrumbs /src/lib)" "breadcrumbs naming no shown item"
}

test_stale_breadcrumb_is_caught() {
    mkdir -p "$T/lib"
    printf '%s\n' 'c=$(UI_NOTAGS=1 ui_menu "Tools" "h" \' \
        '    a  "Open ports - what listens" ) || return' \
        'echo "See: Tools > Open ports, then Tools > Closed doors."' \
        'echo "Or: Tools > Open. Or use '"'"'Open windows'"'"' instead."' >"$T/lib/m.sh"
    local out; out=$(stale_breadcrumbs "$T/lib")
    assert_contains "$out" "'closed doors'" "stale one found"
    assert_contains "$out" "'open'" "a shorter name than the item is stale"
    assert_contains "$out" "'open windows'" "a quoted stale name is found"
    assert_eq 3 "$(grep -c . <<<"$out")" "only the stale ones"
}

test_notags_database() {
    assert_notags /src/lib/modules/45-database/menu.sh "Database" "Databases" "DB users" "Backup now" \
        "Restore" "Restore into" "Backup schedule" "Google Drive"
}

test_notags_deploy() {
    assert_notags /src/lib/modules/47-deploy/menu.sh "Deploy" "Apps" "Logs" "Cloudflare" "Tailscale"
}
test_notags_docker() {
    assert_notags /src/lib/modules/44-docker/menu.sh "Docker"
    assert_notags /src/lib/modules/44-docker/containers.sh 'Container: $n'
    assert_notags /src/lib/modules/44-docker/disk.sh "Docker disk" "Disk usage"
    assert_notags /src/lib/modules/44-docker/logs.sh "Log limits"
}
test_notags_backup() {
    assert_notags /src/lib/modules/48-backup/menu.sh "Server backup" "Restore from" "Restore: parts"
}

# --- lists instead of typing ---------------------------------------------------------------
_pick_env() {
    source /src/lib/shared/pick.sh
    ui_menu()  { shift 2; printf '%s\n' "$@" >"$T/menu"; echo "${UI_DEFAULT:-}" >"$T/default"; _next; }
    ui_input() { echo "INPUT $2 [$3]" >>"$T/ui.log"; _next; }
    ui_msg()   { echo "MSG $2" >>"$T/ui.log"; }
    _next() { local a; a=$(head -n1 "$T/answers"); sed -i 1d "$T/answers"; [[ -n $a ]] || return 1; printf '%s' "$a"; }
}
test_choose_from_list() {
    _pick_env; echo b >"$T/answers"
    assert_eq b "$(choose T text b typed a A b B)" "chosen"
    assert_eq $'a\nA\nb\nB\n...\nType it myself' "$(cat "$T/menu")" "items, typing last"
    assert_eq b "$(cat "$T/default")" "cursor on the current one"
}
test_choose_adds_the_current_value() {
    _pick_env; echo x >"$T/answers"; choose T text x typed a A >/dev/null
    assert_eq x "$(head -n1 "$T/menu")" "current value is offered"
}
test_choose_type_and_back() {
    _pick_env; printf '...\n\n...\nmine\n' >"$T/answers"
    assert_eq mine "$(choose T text "" "Write it:" a A)" "cancel in the box goes back to the list"
    assert_contains "$(cat "$T/ui.log")" "INPUT Write it: []" "asked"
    printf '\n' >"$T/answers"; choose T text "" typed a A >/dev/null; assert_eq 1 $? "cancel in the list"
}
test_choose_without_a_list_is_a_text_box() {
    _pick_env; echo v >"$T/answers"
    assert_eq v "$(choose T text def "Write it:")" "typed"; assert_false "no menu" test -e "$T/menu"
    assert_contains "$(cat "$T/ui.log")" "INPUT Write it: [def]" "with the default"
}
test_choose_time() {
    _pick_env; printf '...\n25:00\n...\n04:15\n' >"$T/answers"
    assert_eq 04:15 "$(choose_time T text 03:30)" "typed time, a bad one is asked again"
    assert_contains "$(cat "$T/ui.log")" "MSG Use HH:MM" "told why"; assert_not_contains "$(cat "$T/menu")" off "no off"
    echo off >"$T/answers"; assert_eq off "$(choose_time T text 03:00 "No report")" "off"
    assert_eq 03:30 "$(echo 03:30 >"$T/answers"; choose_time T text 03:30)" "half past stays"
}
test_choose_ip() {
    _pick_env; ssh_fail_ips() { printf '9 203.0.113.5\n3 198.51.100.7\n'; }; echo 198.51.100.7 >"$T/answers"
    assert_eq 198.51.100.7 "$(choose_ip T text 203.0.113.5)" "chosen"
    assert_not_contains "$(cat "$T/menu")" 203.0.113.5 "own address left out"
}
test_ssh_fail_ips_uses_the_real_address() {
    source /src/lib/modules/10-monitor/dashboard.sh; has_journal() { return 0; }
    journalctl() { printf '%s\n' 'Invalid user from 8.8.8.8 from 203.0.113.5 port 1' 'Failed password for root from 203.0.113.5 port 2 ssh2' 'Failed password for x from 198.51.100.7 port 3 ssh2' 'Accepted key for me from 1.1.1.1 port 3'; }
    assert_eq $'2 203.0.113.5\n1 198.51.100.7' "$(ssh_fail_ips)" "most first"; assert_eq "3 2" "$(ssh_fail_stats)" "stats"
}
test_menu_cursor() {
    UI=whiptail; whiptail() { _record "$@"; }
    UI_DEFAULT=b ui_menu "T" "text" a A b B >/dev/null 2>&1
    assert_contains "$(paste -sd' ' "$T/args")" "--default-item b --menu" "cursor"
    ui_menu "T" "text" a A >/dev/null 2>&1; assert_not_contains "$(cat "$T/args")" "--default-item" "not by default"
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
