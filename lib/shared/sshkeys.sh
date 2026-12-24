# shellcheck shell=bash
# =============================================================================
#  shared/sshkeys.sh - SSH public keys (~/.ssh/authorized_keys)
# =============================================================================

KEY_RE='(ssh-(rsa|ed25519|dss)|ecdsa-sha2-[a-z0-9]+|sk-(ssh-ed25519|ecdsa-sha2-[a-z0-9]+)@openssh\.com) [A-Za-z0-9+/=]+'

auth_keys_file() { echo "$(getent passwd "$1" | cut -d: -f6)/.ssh/authorized_keys"; }

count_ssh_keys() {
    local f; f=$(auth_keys_file "$1")
    [[ -f $f ]] || { echo 0; return; }
    grep -cE "$KEY_RE" "$f"
}
has_ssh_key() { (( $(count_ssh_keys "$1") > 0 )); }

user_keys_menu() { # user
    local u="$1" c
    while :; do
        c=$(UI_NOTAGS=1 ui_menu "SSH keys: $u" "$(count_ssh_keys "$u") key(s) in $(auth_keys_file "$u")
A key lets '$u' log in without a password - safer and needed if you turn off SSH passwords." \
            list   "List keys - every key that can log in (only shows)" \
            add    "Add a key - paste the .pub line" \
            remove "Remove a key - that key can no longer log in") || return
        case $c in
            list)   user_keys_list "$u" ;;
            add)    user_add_key "$u" ;;
            remove) user_remove_key "$u" ;;
        esac
    done
}

# prints: line-number<TAB>type<TAB>fingerprint<TAB>comment
_keys_table_rows() {
    local f n=0 line tmp fp
    f=$(auth_keys_file "$1"); [[ -f $f ]] || return
    tmp=$(mktemp)
    while IFS= read -r line; do
        (( n++ ))
        [[ $line =~ $KEY_RE ]] || continue
        printf '%s\n' "$line" >"$tmp"
        fp=$(ssh-keygen -l -f "$tmp" 2>/dev/null)                 # "256 SHA256:xxx comment (ED25519)"
        printf '%s\t%s\t%s\t%s\n' "$n" "$(awk '{print $NF}' <<<"$fp" | tr -d '()')" \
            "$(awk '{print $2}' <<<"$fp")" "$(cut -d' ' -f3- <<<"$fp" | sed 's/ ([^)]*)$//')"
    done <"$f"
    rm -f "$tmp"
}

user_keys_list() {
    local rows; rows=$(_keys_table_rows "$1")
    if [[ -z $rows ]]; then
        ui_msg "SSH keys: $1" "'$1' has no SSH keys yet.
Add one with: SSH keys > Add a key."; return
    fi
    { printf '#\tTYPE\tFINGERPRINT\tCOMMENT\n%s\n' "$rows" | table 4 52; } | ui_text "SSH keys: $1"
}

user_add_key() { # user
    local u="$1" key f tmp fp home grp
    key=$(ui_input "Add SSH key for $u" "Paste the PUBLIC key - one line starting with ssh-ed25519 or ssh-rsa.
The owner gets it on THEIR computer with:  cat ~/.ssh/id_ed25519.pub") || return 1
    key=$(printf '%s' "$key" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    [[ -z $key ]] && return 1
    if [[ $key == *"PRIVATE KEY"* ]]; then
        ui_msg "SSH key" "That is a PRIVATE key - it must never leave the owner's computer.
Ask them for the file ending in .pub instead."; return 1
    fi
    tmp=$(mktemp); printf '%s\n' "$key" >"$tmp"
    if ! [[ $key =~ $KEY_RE ]] || ! fp=$(ssh-keygen -l -f "$tmp" 2>/dev/null); then
        rm -f "$tmp"; ui_msg "SSH key" "This does not look like a valid public key."; return 1
    fi
    rm -f "$tmp"

    f=$(auth_keys_file "$u")
    if [[ -f $f ]] && grep -qF "$(awk '{print $2}' <<<"${BASH_REMATCH[0]}")" "$f"; then
        ui_msg "SSH key" "This key is already installed for '$u'."; return 0
    fi
    home=$(getent passwd "$u" | cut -d: -f6); grp=$(id -gn "$u")
    install -d -m 700 -o "$u" -g "$grp" "$home/.ssh"
    printf '%s\n' "$key" >>"$f"
    chown "$u:$grp" "$f"; chmod 600 "$f"
    log "OK   ssh key added for $u: $(awk '{print $2}' <<<"$fp")"
    ui_msg "SSH key" "Key added for '$u':
  $fp

'$u' can now log in with:  ssh $u@$(hostname -I 2>/dev/null | awk '{print $1}')"
}

user_remove_key() { # user
    local u="$1" rows items=() n t fp c f
    rows=$(_keys_table_rows "$u")
    [[ -n $rows ]] || { ui_msg "SSH keys: $u" "'$u' has no SSH keys to remove."; return; }
    while IFS=$'\t' read -r n t fp c; do items+=("$n" "$t $fp $c"); done <<<"$rows"
    n=$(ui_menu "Remove key: $u" "Choose the key to remove (number = line in authorized_keys):" "${items[@]}") || return
    ui_yesno "Remove key" "Remove key #$n from '$u'? They cannot log in with it any more." || return
    f=$(auth_keys_file "$u")
    sed -i "${n}d" "$f" && log "OK   ssh key #$n removed for $u"
    ui_msg "Remove key" "Key removed. '$u' now has $(count_ssh_keys "$u") key(s)."
}

# Pick a user, then manage their keys (used by User Management and SSH Manager)
ssh_keys_pick_user() {
    local u
    u=$(pick_user "SSH keys" "" ) || return
    user_keys_menu "$u"
}
