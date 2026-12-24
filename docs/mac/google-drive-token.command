#!/bin/bash
# =============================================================================
#  google-drive-token.command - get the Google Drive token for server-manager
#
#  Double-click on a Mac. It downloads rclone into a temporary folder (nothing
#  is installed), opens Google in your browser, and copies the token line to
#  the clipboard. Then paste it on the server:
#      server-manager > Database > Google Drive > Connect Google Drive
# =============================================================================
set -u
RCLONE_VERSION=v1.68.2          # prints the token as plain JSON, as server-manager expects

cd "$(mktemp -d -t sm-drive)" || exit 1
work=$PWD
trap 'cd /; rm -rf "$work"' EXIT

echo "== Google Drive token for server-manager =="
echo
case $(uname -m) in
    arm64)  arch=arm64 ;;
    x86_64) arch=amd64 ;;
    *) echo "Unknown Mac type: $(uname -m)"; read -r -p "Press Enter to close." _; exit 1 ;;
esac

zip="rclone-$RCLONE_VERSION-osx-$arch.zip"
echo "1/3 Downloading rclone $RCLONE_VERSION ($arch) into a temporary folder..."
if ! curl -fsSL -o "$zip" "https://downloads.rclone.org/$RCLONE_VERSION/$zip" || ! unzip -q "$zip"; then
    echo "    Download failed - check the internet connection."
    read -r -p "Press Enter to close." _; exit 1
fi
rclone="$work/${zip%.zip}/rclone"
chmod +x "$rclone"

echo
echo "2/3 Your browser opens Google now."
echo "    Log in with the account that should keep the backups, then press Allow."
echo "    (Come back to this window when the browser says Success.)"
echo
"$rclone" authorize "drive" 2>&1 | tee "$work/out.txt"

token=$(sed -n '/--->/,/<---/p' "$work/out.txt" | grep -m1 '^{.*access_token.*}$')
[[ -n $token ]] || token=$(grep -m1 -o '{"access_token".*}' "$work/out.txt")

echo
if [[ -z $token ]]; then
    echo "3/3 No token was found. Run this file again and finish the login in the browser."
    read -r -p "Press Enter to close." _; exit 1
fi
printf '%s' "$token" | pbcopy
echo "3/3 Done - the token is COPIED to the clipboard."
echo
echo "    On the server open:  server-manager > Database > Google Drive > Connect Google Drive"
echo "    and paste it (Cmd+V in Terminal)."
echo
echo "    Keep it private: it gives access to your Google Drive."
echo
read -r -p "Press Enter to close." _
