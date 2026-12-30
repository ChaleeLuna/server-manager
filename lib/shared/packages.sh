# shellcheck shell=bash
# =============================================================================
#  shared/packages.sh - package updates, security updates, automatic updates, reboot
# =============================================================================

# The tool runs with pipefail: "cmd | grep -q" is false now and then although it matches, when
# grep stops reading before a long cmd has written everything. So: read it all, then look.
autoupd_enabled() {
    case $(pkg_mgr) in
        apt) dpkg -s unattended-upgrades >/dev/null 2>&1 \
                 && apt-config dump 2>/dev/null | awk '
                        $1 == "APT::Periodic::Unattended-Upgrade" {on = $2} $1 == "APT::Periodic::Enable" {all = $2}
                        END {exit !(on != "" && on !~ /^"0?"/ && all !~ /^"0"/)}' ;;
        dnf) systemctl is-enabled dnf-automatic-install.timer >/dev/null 2>&1 \
                 || systemctl is-enabled dnf-automatic.timer >/dev/null 2>&1 ;;
        *)   return 1 ;;
    esac
}

opt_fix_autoupd() {
    case $(pkg_mgr) in
        apt)
            run_visible "Installing unattended-upgrades" env DEBIAN_FRONTEND=noninteractive apt-get install -y unattended-upgrades || return
            cat >/etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
// Managed by server-manager (autoupd)
APT::Periodic::Enable "1";
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF
            ;;
        dnf)
            run_visible "Installing dnf-automatic" dnf install -y dnf-automatic || return
            sed -i 's/^upgrade_type.*/upgrade_type = security/' /etc/dnf/automatic.conf 2>/dev/null
            systemctl enable --now dnf-automatic-install.timer ;;
        *) return ;;
    esac
    opt_mark autoupd "automatic security updates"
    if ! autoupd_enabled; then
        ui_msg "Automatic updates" "They are still off: another setting wins. Look in:
$(grep -lsE 'APT::Periodic::(Enable|Unattended-Upgrade)' /etc/apt/apt.conf /etc/apt/apt.conf.d/* | grep -v '/20auto-upgrades$')"
        return 1
    fi
    ui_msg "Done" "Security updates now install automatically every day.
The server is NOT rebooted automatically - Updates shows
'Reboot needed' when a reboot is due (reboot: Server Settings > Power)."
}

opt_run_updates() {
    cache_clear updates
    case $(pkg_mgr) in
        apt) run_visible "Installing updates" bash -c 'apt-get update && DEBIAN_FRONTEND=noninteractive apt-get -y \
                -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold upgrade' ;;
        dnf) run_visible "Installing updates" dnf -y upgrade ;;
    esac
    [[ -f /var/run/reboot-required ]] && ui_msg "Updates" "Updates installed. A reboot is needed to finish: Server Settings > Power."
}

opt_reboot() {
    local c pkgs
    pkgs=$(sort -u /var/run/reboot-required.pkgs 2>/dev/null | xargs)
    c=$(UI_NOTAGS=1 ui_menu "Reboot" "A reboot finishes kernel / system library updates.${pkgs:+
Updated: $pkgs}" \
        tonight "Tonight - reboot at 03:00 (recommended)" \
        now     "Now - reboot right away, everyone is disconnected" \
        cancel  "Cancel - stop a scheduled reboot") || return
    case $c in
        tonight) run shutdown -r 03:00 "Scheduled reboot by server-manager" && ui_msg "Reboot" "Reboot scheduled for 03:00. Cancel with this menu or: shutdown -c" ;;
        now)     ui_yesno "Reboot NOW" "Reboot the server now? All sessions and services stop for a minute." \
                     && { log "REBOOT now"; systemctl reboot; } ;;
        cancel)  run shutdown -c && ui_msg "Reboot" "Scheduled reboot cancelled." ;;
    esac
}

pending_updates() {
    case $(pkg_mgr) in
        apt) apt list --upgradable 2>/dev/null | grep -c 'upgradable from' ;;
        dnf) dnf -q check-update 2>/dev/null | grep -cE '^[[:alnum:]]' ;;
        *)   echo 0 ;;
    esac
}

# Number of pending SECURITY updates (uses the package cache; refresh with update_package_lists)
security_updates_count() {
    case $(pkg_mgr) in
        apt) apt-get -s -o Debug::NoLocking=1 upgrade 2>/dev/null | grep '^Inst' | grep -ci -- '-security' ;;
        dnf) dnf -q updateinfo list --security 2>/dev/null | grep -c . ;;
        *)   echo 0 ;;
    esac
}

# "package<TAB>current<TAB>new<TAB>security|-" for every pending update
pending_updates_table() {
    case $(pkg_mgr) in
        apt) apt list --upgradable 2>/dev/null | awk -F'[/ ]' '/upgradable from/ {
                 sec = ($2 ~ /-security/) ? "security" : "-"
                 cur = $0; sub(/.*upgradable from: /, "", cur); sub(/\]$/, "", cur)
                 print $1 "\t" cur "\t" $3 "\t" sec }' ;;
        dnf) local secs; secs=" $(dnf -q updateinfo list --security 2>/dev/null | awk '{print $3}' | tr '\n' ' ') "
             dnf -q check-update 2>/dev/null | awk 'NF == 3 && $1 ~ /\./ {print $1 "\t" "-" "\t" $2}' \
                 | while IFS=$'\t' read -r p c n; do
                     printf '%s\t%s\t%s\t%s\n' "${p%.*}" "$c" "$n" "$([[ $secs == *" ${p%.*}-$n"* ]] && echo security || echo -)"
                 done ;;
    esac
}

update_package_lists() {
    cache_clear updates
    case $(pkg_mgr) in
        apt) run_visible "Checking for updates (apt-get update)" apt-get update ;;
        dnf) run_visible "Checking for updates (dnf makecache)" dnf makecache ;;
        *)   ui_msg "Updates" "No supported package manager (apt / dnf) found."; return 1 ;;
    esac
}

install_security_updates() {
    cache_clear updates
    case $(pkg_mgr) in
        apt) if ! command -v unattended-upgrade >/dev/null; then
                 run_visible "Installing unattended-upgrades" env DEBIAN_FRONTEND=noninteractive apt-get install -y unattended-upgrades || return
             fi
             run_visible "Installing security updates" bash -c 'apt-get update -q && unattended-upgrade -v' ;;
        dnf) run_visible "Installing security updates" dnf -y upgrade --security ;;
        *)   return 1 ;;
    esac
    [[ -f /var/run/reboot-required ]] && ui_msg "Security updates" "Installed. A reboot is needed to finish: Server Settings > Power."
}

undo_autoupd() {
    if [[ $(pkg_mgr) == apt ]]; then
        sed -i 's/"1";/"0";/' /etc/apt/apt.conf.d/20auto-upgrades 2>/dev/null
    else
        systemctl disable --now dnf-automatic-install.timer 2>/dev/null
    fi
    opt_unmark autoupd
}
