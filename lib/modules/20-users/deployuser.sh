# shellcheck shell=bash
# =============================================================================
#  users/deployuser.sh - accounts that can deploy chosen apps and nothing else
#
#  Four locks, each made by root and out of the user's reach:
#    sshd   Match Group: SSH key only, no terminal, no forwarding, always runs DU_COMMAND
#    script DU_COMMAND: takes one app name and asks sudo for the deploy
#    shell  the same script is the login shell, so without the sshd rule there is no terminal
#    sudo   the rule names every allowed app; no wildcard
# =============================================================================

DU_SSH_FILE="/etc/ssh/sshd_config.d/04-server-manager-deploy.conf"

du_command_text() {
    cat <<EOT
#!/bin/bash
# Managed by server-manager: all that the members of $DEPLOY_GROUP can run over SSH
app=\${SSH_ORIGINAL_COMMAND:-}
app=\${app#deploy }
if [[ ! \$app =~ ^[a-z][a-z0-9-]*\$ ]]; then
    echo "This account can only deploy. Usage: ssh \$(id -un)@<server> <app>" >&2
    exit 2
fi
exec /usr/bin/sudo -n $(dp_base_dir)/server-manager.sh --deploy "\$app"
EOT
}

du_ssh_text() {
    cat <<EOT
Match Group $DEPLOY_GROUP
    AuthenticationMethods publickey
    ForceCommand $DU_COMMAND
    PermitTTY no
    DisableForwarding yes
    PermitUserRC no
EOT
}

# du_setup  - group, script and sshd rule; safe to run again
du_setup() {
    local want; want=$(du_ssh_text)
    group_exists "$DEPLOY_GROUP" || run groupadd -r "$DEPLOY_GROUP" || return 1
    install -d -m 755 -o root -g root "$(dirname "$DU_COMMAND")" &&
        du_command_text >"$DU_COMMAND.new" && chown root:root "$DU_COMMAND.new" && chmod 755 "$DU_COMMAND.new" &&
        mv -f "$DU_COMMAND.new" "$DU_COMMAND" || { ui_msg "Deploy user" "Could not write $DU_COMMAND."; return 1; }
    [[ -f $DU_SSH_FILE && $(grep -v '^#' "$DU_SSH_FILE") == "$want" ]] && return 0
    ssh_apply "$DU_SSH_FILE" "$want"
}

# du_rule <app...>  - the sudo rule: exactly these apps
du_rule() {
    local a out=""
    for a in "$@"; do out+="${out:+, }$(dp_base_dir)/server-manager.sh --deploy $a"; done
    printf 'ALL=(root) NOPASSWD: %s' "$out"
}

# du_apps <user>  - the apps the user may deploy, one per line
du_apps() { grep -v '^#' "$(sudoers_file "$1")" 2>/dev/null | grep -oE -- '--deploy [a-z][a-z0-9-]*' | cut -d' ' -f2; }

# du_pick_apps <user> [chosen app...]  - prints the ticked apps
du_pick_apps() {
    local u=$1 a items=() sel; shift
    for a in $(dp_list_apps); do
        items+=("$a" "deploy $a" "$([[ " $* " == *" $a "* ]] && echo ON || echo OFF)")
    done
    (( ${#items[@]} )) || { ui_msg "Deploy user" "There is no app yet. Add one first: Deploy > Apps."; return 1; }
    sel=$(ui_checklist "Apps for $u" "Which apps may '$u' deploy? Space = tick, Enter = OK." "${items[@]}") || return 1
    [[ -n $sel ]] || { ui_msg "Deploy user" "No app was ticked - nothing changed."; return 1; }
    printf '%s\n' "$sel"
}

user_add_deploy() {
    local u apps
    [[ -n $(dp_list_apps) ]] || { ui_msg "Deploy user" "There is no app yet. Add one first: Deploy > Apps."; return; }
    while :; do
        u=$(ui_input "Add deploy user (1/2)" "Login name. One account per person or CI system, so that each can be
removed alone. Example: deploy-somchai" "deploy") || return
        if ! valid_name "$u"; then ui_msg "Add user" "Invalid username: '$u'"; continue; fi
        if user_exists "$u";  then ui_msg "Add user" "User '$u' already exists."; continue; fi
        break
    done
    apps=$(du_pick_apps "$u") || return
    ui_yesno "Add deploy user (2/2)" "Create '$u'?

  Can       : deploy ${apps//$'\n'/, } (the code that was pushed last)
  Log in    : SSH key only, no password
  Cannot    : open a terminal, copy files, forward ports, use sudo for
              anything else, use Docker, change .env or settings" || return

    du_setup || return
    run useradd -m -s "$DU_COMMAND" -c "Deploy only" -G "$DEPLOY_GROUP" "$u" || return
    # shellcheck disable=SC2086
    if ! run usermod -p '*' "$u" || ! sudo_write "$u" "$(du_rule $apps)"; then      # * = no password fits, keys work
        run userdel -r "$u"; return 1
    fi
    chmod 750 "$(getent passwd "$u" | cut -d: -f6)" 2>/dev/null
    ui_msg "Deploy user created" "'$u' can log in as soon as an SSH key is added (next screen).

The owner runs this on THEIR computer and sends you the output:
  cat ~/.ssh/id_ed25519.pub"
    user_add_key "$u" || ui_msg "SSH key" "No key was added, so '$u' cannot log in yet.
Add it later: User Management > SSH keys."
    ui_msg "How to deploy" "'$u' deploys from their own computer with:

  ssh $u@<server> ${apps%%$'\n'*}

The output of the deploy is shown there. To change the apps:
Edit user > Deploy apps."
}

user_deploy_apps() { # user  - change which apps
    local u=$1 apps
    # shellcheck disable=SC2046
    apps=$(du_pick_apps "$u" $(du_apps "$u")) || return
    du_setup && run gpasswd -a "$u" "$DEPLOY_GROUP" || return
    # shellcheck disable=SC2086
    sudo_write "$u" "$(du_rule $apps)" && ui_msg "Deploy apps" "'$u' can now deploy: ${apps//$'\n'/, }"
}

# du_lose_text <user>  - what the account has now and will lose
du_lose_text() {
    local u=$1 g own; own=$(id -gn "$u")
    g=$(id -nG "$u" | tr ' ' '\n' | grep -vxE "$own|$DEPLOY_GROUP" | paste -sd, | sed 's/,/, /g')
    echo "  Password  : turned off (SSH keys stay: $(count_ssh_keys "$u"))"
    echo "  Shell     : $(getent passwd "$u" | cut -d: -f7) - no terminal any more"
    echo "  Groups    : ${g:-none}"
    echo "  sudo      : $(is_sudo "$u" && echo "yes, removed" || echo none)"
    echo "  Cron jobs : $(crontab -l -u "$u" 2>/dev/null | grep -cvE '^[[:space:]]*(#|$)') (saved in /root/server-manager-backup, then removed)"
    echo "  Running   : $(pgrep -u "$u" 2>/dev/null | wc -l) program(s), stopped"
}

# user_make_deploy <user>  - an existing account becomes deploy only
user_make_deploy() {
    local u=$1 apps own j other bk=/root/server-manager-backup
    guard "$u" || return 1
    is_banned "$u" && { ui_msg "Make deploy only" "'$u' is banned. Unban it first."; return 1; }
    own=$(id -gn "$u")
    [[ ! $own =~ $DANGER_GROUPS_RE ]] || { ui_msg "Make deploy only" "The primary group of '$u' is $own, which gives it root's power.
Change it first: Edit user > Primary group."; return 1; }
    apps=$(du_pick_apps "$u") || return 1
    ui_yesno "Make deploy only" "Turn '$u' into an account that can only deploy ${apps//$'\n'/, }?

It loses:
$(du_lose_text "$u")

Its home folder and files are kept." || return 1

    du_setup || return 1
    # first what gives power, then the new rule: a failure half way leaves less, never more
    rm -f "$(sudoers_file "$u")"
    run usermod -s "$DU_COMMAND" -G "$DEPLOY_GROUP" -p '*' "$u" || return 1
    if crontab -l -u "$u" >/dev/null 2>&1; then
        mkdir -p "$bk" && chmod 700 "$bk" && crontab -l -u "$u" >"$bk/crontab-$u-$(date +%Y%m%d-%H%M%S)" && run crontab -r -u "$u"
    fi
    if command -v atq >/dev/null; then for j in $(atq 2>/dev/null | awk -v u="$u" '$NF == u {print $1}'); do run atrm "$j"; done; fi
    command -v loginctl >/dev/null && loginctl disable-linger "$u" >/dev/null 2>&1
    pkill -KILL -u "$u" 2>/dev/null
    # shellcheck disable=SC2086
    sudo_write "$u" "$(du_rule $apps)" || return 1
    log "users: $u is deploy only now: ${apps//$'\n'/ }"
    other=$(grep -rlE "^[[:space:]]*$u[[:space:]]" /etc/sudoers /etc/sudoers.d 2>/dev/null | grep -vxF "$(sudoers_file "$u")")
    ui_msg "Make deploy only" "'$u' can only deploy now:

  ssh $u@<server> ${apps%%$'\n'*}
$( (( $(count_ssh_keys "$u") )) || printf '\nIt has no SSH key yet, so it cannot log in: User Management > SSH keys.\n')${other:+
WARNING: other sudo rules still name $u, remove them with visudo:
$other}"
}
