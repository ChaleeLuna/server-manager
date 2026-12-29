# shellcheck shell=bash
# =============================================================================
#  lib/ui.sh - UI layer (whiptail / dialog / plain text) and table renderer
#
#  Every box is sized to the terminal: long menu items are shortened, long text
#  is wrapped, and tables are fitted to the width (long cells wrap onto extra
#  lines instead of running off the screen).
# =============================================================================

# Sets H (max box height), W (box width), COLS (terminal columns)
term_size() {
    local l="" c=""
    read -r l c < <(stty size </dev/tty 2>/dev/null)
    [[ $l =~ ^[0-9]+$ ]] || l=$(tput lines 2>/dev/null)
    [[ $c =~ ^[0-9]+$ ]] || c=$(tput cols 2>/dev/null)
    [[ $l =~ ^[0-9]+$ ]] || l=24
    [[ $c =~ ^[0-9]+$ ]] || c=80
    COLS=$c
    H=$(( l - 2 )); (( H > 40 )) && H=40; (( H < 10 )) && H=10
    W=$(( c - 4 )); (( W > 120 )) && W=120; (( W < 40 )) && W=40
}

# Usable characters per line inside a text box
text_width() {
    term_size
    if [[ $UI == plain ]]; then echo $(( COLS - 1 )); else echo $(( W - 6 )); fi
}

_lines() { printf '%s\n' "$1" | fold -s -w "$2" | wc -l; }          # text width -> lines
_fit()   { local s="$1" n="$2"; (( n < 4 )) && n=4; (( ${#s} > n )) && s="${s:0:n-2}.."; printf '%s' "$s"; }
# after a ui_info box the screen may hold leftovers that newt does not redraw
# Top line of every screen: tool, host, admin, current date / time (taken when the screen opens)
backtitle() {
    printf '%s v%s  |  %s  |  admin: %s  |  %s' "$APP" "$VERSION" "$(hostname | cut -c1-20)" "$ADMIN" "$(date '+%a %d %b %Y  %H:%M %Z')"
}
_box()   { [[ -n ${UI_DIRTY:-} ]] && clear >/dev/tty; "$UI" --backtitle "$(backtitle)" "$@" 3>&1 1>&2 2>&3; }

# ui_msg title text
ui_msg() {
    term_size
    if [[ $UI == plain ]]; then
        printf '\n== %s ==\n' "$1" >&2
        printf '%s\n' "$2" | fold -s -w $(( COLS - 1 )) >&2
        printf '[Enter] ' >&2; read -r _ </dev/tty; return 0
    fi
    local n; n=$(_lines "$2" $(( W - 4 )))
    if (( n + 7 > H )); then printf '%s\n' "$2" | ui_text "$1"; return 0; fi
    _box --title "$1" --msgbox "$2" $(( n + 7 )) "$W"
}

# ui_yesno title text   -> 0 = yes
ui_yesno() {
    term_size
    if [[ $UI == plain ]]; then
        local a
        printf '\n== %s ==\n' "$1" >&2
        printf '%s\n' "$2" | fold -s -w $(( COLS - 1 )) >&2
        printf '[y/N] ' >&2; read -r a </dev/tty
        [[ $a =~ ^[Yy] ]]; return
    fi
    local n; n=$(_lines "$2" $(( W - 4 ))); n=$(( n + 7 )); (( n > H )) && n=$H
    _box --title "$1" --yesno "$2" "$n" "$W"
}

# ui_input title text [default]
ui_input() {
    term_size
    if [[ $UI == plain ]]; then
        local a
        printf '\n== %s ==\n' "$1" >&2
        printf '%s\n' "$2" | fold -s -w $(( COLS - 1 )) >&2
        printf '[%s] > ' "${3:-}" >&2
        read -r a </dev/tty || return 1
        printf '%s' "${a:-${3:-}}"; return 0
    fi
    local n; n=$(_lines "$2" $(( W - 4 ))); n=$(( n + 8 )); (( n > H )) && n=$H
    _box --title "$1" --inputbox "$2" "$n" "$W" "${3:-}"
}

# ui_password title text
ui_password() {
    term_size
    if [[ $UI == plain ]]; then
        local a
        printf '\n== %s ==\n%s\n> ' "$1" "$2" >&2
        read -rs a </dev/tty || return 1; echo >&2
        printf '%s' "$a"; return 0
    fi
    local n; n=$(_lines "$2" $(( W - 4 ))); n=$(( n + 8 )); (( n > H )) && n=$H
    _box --title "$1" --passwordbox "$2" "$n" "$W"
}

# UI_NOTAGS=1 before ui_menu / ui_checklist hides the tag column: only the text
# shows, so it can be longer. The chosen tag is returned as before.
_notags() { [[ ${UI_NOTAGS:-} == 1 ]] || return 1; case $UI in dialog) echo --no-tags ;; *) echo --notags ;; esac; }
# plain mode reads the answer from the terminal (stdin when there is none, as in tests)
_tty_in() { if { : </dev/tty; } 2>/dev/null; then echo /dev/tty; else echo /dev/stdin; fi; }

# ui_menu title text tag item [tag item ...]   -> chosen tag
# UI_DEFAULT=<tag> before it puts the cursor on that item (not in plain mode)
ui_menu() {
    local title="$1" text="$2"; shift 2
    term_size
    local maxtag=0 i t avail items=() nt
    for (( i = 1; i <= $#; i += 2 )); do t=${!i}; (( ${#t} > maxtag )) && maxtag=${#t}; done
    nt=$(_notags) && maxtag=0

    if [[ $UI == plain ]]; then
        local tags=() c n=1
        avail=$(( COLS - maxtag - 9 ))
        printf '\n==== %s ====\n' "$title" >&2
        printf '%s\n' "$text" | fold -s -w $(( COLS - 1 )) >&2
        while (( $# >= 2 )); do
            tags+=("$1")
            if [[ -n $nt ]]; then printf ' %3d) %s\n' "$n" "$(_fit "$2" "$avail")" >&2
            else printf ' %3d) %-*s  %s\n' "$n" "$maxtag" "$1" "$(_fit "$2" "$avail")" >&2; fi
            shift 2; (( n++ ))
        done
        printf '   0) Back\n> ' >&2
        read -r c <"$(_tty_in)" || return 1
        [[ $c =~ ^[0-9]+$ ]] && (( c >= 1 && c <= ${#tags[@]} )) || return 1
        printf '%s' "${tags[c-1]}"; return 0
    fi

    avail=$(( W - maxtag - 12 ))
    while (( $# >= 2 )); do items+=("$1" "$(_fit "$2" "$avail")"); shift 2; done
    local tl n lh h
    tl=$(_lines "$text" $(( W - 4 )))
    n=$(( ${#items[@]} / 2 ))
    lh=$(( H - 7 - tl )); (( lh < 3 )) && lh=3
    (( n > lh )) && n=$lh
    h=$(( n + tl + 7 )); (( h > H )) && h=$H
    _box --title "$title" ${nt:+"$nt"} ${UI_DEFAULT:+--default-item "$UI_DEFAULT"} --menu "$text" "$h" "$W" "$n" "${items[@]}"
}

# ui_checklist title text tag item ON|OFF ...   -> selected tags, one per line
ui_checklist() {
    local title="$1" text="$2"; shift 2
    term_size
    local maxtag=0 i t avail items=() nt
    for (( i = 1; i <= $#; i += 3 )); do t=${!i}; (( ${#t} > maxtag )) && maxtag=${#t}; done
    nt=$(_notags) && maxtag=0

    if [[ $UI == plain ]]; then
        local tags=() states=() c n=1 x
        avail=$(( COLS - maxtag - 13 ))
        printf '\n==== %s ====\n' "$title" >&2
        printf '%s\n' "$text" | fold -s -w $(( COLS - 1 )) >&2
        while (( $# >= 3 )); do
            tags+=("$1"); states+=("$3")
            x=' '; [[ $3 == ON ]] && x=x
            if [[ -n $nt ]]; then printf ' %3d) [%s] %s\n' "$n" "$x" "$(_fit "$2" "$avail")" >&2
            else printf ' %3d) [%s] %-*s  %s\n' "$n" "$x" "$maxtag" "$1" "$(_fit "$2" "$avail")" >&2; fi
            shift 3; (( n++ ))
        done
        printf 'Numbers to TOGGLE (space separated), Enter = save, q = cancel\n> ' >&2
        read -r c <"$(_tty_in)" || return 1
        [[ $c == q ]] && return 1
        for n in $c; do
            [[ $n =~ ^[0-9]+$ ]] && (( n >= 1 && n <= ${#tags[@]} )) || continue
            if [[ ${states[n-1]} == ON ]]; then states[n-1]=OFF; else states[n-1]=ON; fi
        done
        for i in "${!tags[@]}"; do [[ ${states[i]} == ON ]] && printf '%s\n' "${tags[i]}"; done
        return 0
    fi

    avail=$(( W - maxtag - 16 ))
    while (( $# >= 3 )); do items+=("$1" "$(_fit "$2" "$avail")" "$3"); shift 3; done
    local tl n lh h
    tl=$(_lines "$text" $(( W - 4 )))
    n=$(( ${#items[@]} / 3 ))
    lh=$(( H - 7 - tl )); (( lh < 3 )) && lh=3
    (( n > lh )) && n=$lh
    h=$(( n + tl + 7 )); (( h > H )) && h=$H
    _box --title "$title" ${nt:+"$nt"} --separate-output --checklist "$text" "$h" "$W" "$n" "${items[@]}"
}

# wrap_text <width>  - wraps long lines at spaces; continuation lines keep the
#                     indent of the original line (+2), so lists stay readable
wrap_text() {
    expand -t 4 | awk -v tw="$1" '
    {
        line = $0
        if (length(line) <= tw) { print line; next }
        match(line, /^ */); ind = RLENGTH
        c = index(line, " : ")
        if (c > 0 && c < 40) ind = c + 2      # "Label : value" -> align under value
        else ind += 2
        if (ind > tw / 2) ind = 4
        pad = sprintf("%" ind "s", "")
        first = 1
        while (length(line) > tw) {
            cut = 0
            for (i = tw; i > ind + 1; i--) if (substr(line, i, 1) == " ") { cut = i; break }
            if (cut == 0) cut = tw
            print substr(line, 1, cut)
            line = substr(line, cut + 1); sub(/^ +/, "", line); line = pad line
        }
        print line
    }'
}

# ui_text title   (content on stdin) - scrollable, wrapped to the box width
ui_text() {
    local tw
    term_size                      # sets H / W in this shell (not a subshell)
    if [[ $UI == plain ]]; then tw=$(( COLS - 1 )); else tw=$(( W - 6 )); fi
    wrap_text "$tw" >"$TMP_FILE"
    case $UI in
        whiptail) [[ -n ${UI_DIRTY:-} ]] && clear >/dev/tty
                  # --scrolltext only when needed: newt hides the right border with it
                  local n h scroll=(); n=$(wc -l <"$TMP_FILE")
                  h=$(( n + 7 )); (( h > H )) && { h=$H; scroll=(--scrolltext); }
                  whiptail --backtitle "$(backtitle)" \
                      --title "$1" "${scroll[@]}" --textbox "$TMP_FILE" "$h" "$W" ;;
        dialog)   dialog --backtitle "$(backtitle)" \
                      --title "$1" --exit-label "Back" --textbox "$TMP_FILE" "$H" "$W" ;;
        *)        printf '\n==== %s ====\n' "$1" >&2
                  if command -v less >/dev/null; then
                      less -RXF "$TMP_FILE" </dev/tty >/dev/tty
                  else
                      cat "$TMP_FILE" >&2
                  fi
                  printf '[Enter] ' >&2; read -r _ </dev/tty ;;
    esac
    return 0
}

# table "<flex cols>" [cap]
#   stdin : TAB separated rows, first row = header
#   flex  : comma separated column numbers that may wrap (default: last column)
#   cap   : max width of the other columns (default 20, longer cells end with ~)
#   Prints a table that fits text_width; pipe it into ui_text.
table() {
    local tw; tw=$(text_width)
    awk -v tw="$tw" -v flex="${1:-}" -v cap="${2:-20}" '
    BEGIN { FS = "\t"; nf = split(flex, fl, ","); for (j = 1; j <= nf; j++) isflex[fl[j] + 0] = 1 }
    {
        row[NR] = $0; n = split($0, f, "\t"); if (n > nc) nc = n
        for (i = 1; i <= n; i++) {
            if (length(f[i]) > w[i]) w[i] = length(f[i])
            if (NR == 1) hw[i] = length(f[i])
        }
    }
    END {
        if (nf == 0) isflex[nc] = 1
        fixed = 0; fmax = 0
        for (i = 1; i <= nc; i++) {
            if (isflex[i]) fmax += w[i]
            else { if (w[i] > cap) w[i] = cap; fixed += w[i] }
        }
        avail = tw - fixed - 2 * (nc - 1)
        if (fmax > avail)
            for (i = 1; i <= nc; i++) if (isflex[i]) {
                nw = int(avail * w[i] / fmax); if (nw < 6) nw = 6; if (nw < hw[i]) nw = hw[i]; w[i] = nw }
        # header minimums may push the total over the width: shrink the widest flex column
        while (1) {
            tot = 0; big = 0
            for (i = 1; i <= nc; i++) if (isflex[i]) { tot += w[i]; if (w[i] > 6 && (big == 0 || w[i] > w[big])) big = i }
            if (tot <= avail || big == 0) break
            w[big]--
        }

        for (r = 1; r <= NR; r++) {
            n = split(row[r], f, "\t"); maxl = 1
            for (i = 1; i <= nc; i++) if (isflex[i]) { cnt[i] = wrap(f[i], w[i], i); if (cnt[i] > maxl) maxl = cnt[i] }
            for (l = 1; l <= maxl; l++) {
                out = ""
                for (i = 1; i <= nc; i++) {
                    if (isflex[i]) cell = (l <= cnt[i]) ? buf[i, l] : ""
                    else           cell = (l == 1) ? trunc(f[i], w[i]) : ""
                    out = out sprintf("%-" w[i] "s", cell) ((i < nc) ? "  " : "")
                }
                sub(/ +$/, "", out); print out
            }
            if (r == 1) {
                out = ""
                for (i = 1; i <= nc; i++) out = out dashes(w[i]) ((i < nc) ? "  " : "")
                print out
            }
        }
    }
    function trunc(s, n) { return (length(s) > n) ? substr(s, 1, n - 1) "~" : s }
    function dashes(n,   s) { s = ""; while (n-- > 0) s = s "-"; return s }
    function wrap(s, n, col,   k, p, i, c) {
        k = 0
        while (length(s) > n) {
            p = 0
            for (i = n; i > 1; i--) { c = substr(s, i, 1); if (c == " " || c == ",") { p = i; break } }
            if (p == 0) p = n
            buf[col, ++k] = substr(s, 1, p); s = substr(s, p + 1); sub(/^ +/, "", s)
        }
        buf[col, ++k] = s
        return k
    }'
}

# ui_info title text  - "please wait" box that does not wait for a key
ui_info() {
    term_size
    if [[ $UI == plain ]]; then printf '\n%s ...\n' "$2" >&2; return 0; fi
    UI_DIRTY=1
    local n; n=$(_lines "$2" $(( W - 4 )))
    if [[ $UI == whiptail ]]; then   # whiptail infobox needs TERM=ansi to stay visible
        TERM=ansi whiptail --title "$1" --infobox "$2" $(( n + 4 )) "$W" >/dev/tty 2>&1
    else
        dialog --title "$1" --infobox "$2" $(( n + 4 )) "$W" >/dev/tty 2>&1
    fi
}

# run_visible title cmd...  - runs a long command in the plain terminal so the
#                             output (apt, downloads ...) is visible, then waits
run_visible() {
    local title="$1"; shift
    [[ $UI != plain ]] && clear
    printf '==== %s ====\n\n' "$title"
    "$@"
    local rc=$?
    if (( rc == 0 )); then log "OK   $*"; else log "FAIL $* (exit $rc)"; fi
    printf '\n%s Press Enter to continue...' "$( (( rc == 0 )) && echo "Done." || echo "FAILED (exit code $rc).")"
    read -r _ </dev/tty
    return $rc
}
