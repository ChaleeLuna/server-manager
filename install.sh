#!/usr/bin/env bash
# Installs server-manager in /opt/server-manager:
#   curl -fsSL https://raw.githubusercontent.com/ChaleeLuna/server-manager/main/install.sh | sudo bash
# Newer versions come from its menu: Updates.
set -u

main() {
    local api=${SERVER_MANAGER_RELEASE_API:-https://api.github.com/repos/ChaleeLuna/server-manager/releases/latest}
    local root=${SM_ROOT:-} dir json url tag tmp f old c      # SM_ROOT: tests
    dir=$root/opt/server-manager
    die() { echo "server-manager: $1" >&2; exit 1; }

    [[ $(uname -s) == Linux ]] || die "this is for a Linux server."
    (( EUID == 0 )) || die "run it as root: curl ... | sudo bash"
    for c in curl tar; do command -v "$c" >/dev/null || die "$c is needed. Install it first."; done
    [[ ! -e $dir && ! -L $dir ]] || die "$dir is already there. Update it from the menu: Updates."
    # a copy in another folder is moved, not doubled: its timers and sudo rules name that folder
    old=$(cat "$root"/etc/systemd/system/server-manager*.service "$root"/etc/sudoers.d/server-manager-deploy 2>/dev/null |
        grep -oE '/[^" ]*/server-manager\.sh' | head -n1)
    [[ -z $old || ! -e $old ]] || die "it is already installed in $(dirname "$old").
Start that one, update it, then use: Updates > Folders > Move this tool."

    json=$(curl -fsSL --max-time 30 "$api") || die "could not reach GitHub."
    tag=$(sed -nE 's/.*"tag_name": *"([^"]+)".*/\1/p' <<<"$json" | head -n1)
    url=$(sed -nE 's/.*"tarball_url": *"([^"]+)".*/\1/p' <<<"$json" | head -n1)
    [[ -n $tag && -n $url ]] || die "GitHub gave no release."
    echo "Installing server-manager $tag in $dir ..."
    mkdir -p "$root/opt" && tmp=$(mktemp -d "$root/opt/.server-manager-XXXXXX") || die "could not write in $root/opt."
    # shellcheck disable=SC2064
    trap "rm -rf -- '$tmp'" EXIT
    mkdir "$tmp/tool"
    curl -fsSL --max-time 120 -o "$tmp/t.tar.gz" "$url" && tar -xzf "$tmp/t.tar.gz" --strip-components=1 -C "$tmp/tool" ||
        die "could not download the release."
    grep -qx "VERSION=\"${tag#v}\"" "$tmp/tool/lib/core.sh" 2>/dev/null || die "the download is not server-manager $tag."
    while IFS= read -r -d '' f; do bash -n "$f" || die "the download is damaged."; done < <(find "$tmp/tool" -name '*.sh' -print0)
    chown -R root:root "$tmp/tool"; chmod -R go-w "$tmp/tool"; chmod 755 "$tmp/tool" "$tmp/tool/server-manager.sh"
    mv -T "$tmp/tool" "$dir" || die "could not put it in $dir."
    if [[ ! -e $root/usr/local/bin/server-manager || -L $root/usr/local/bin/server-manager ]]; then
        mkdir -p "$root/usr/local/bin"; ln -sfn "$dir/server-manager.sh" "$root/usr/local/bin/server-manager"
    fi
    echo "Done. Start it with:  sudo server-manager"
}
main "$@"
