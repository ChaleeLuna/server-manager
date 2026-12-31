#!/usr/bin/env bash
# The website on a real systemd (Ubuntu 24.04 in a container), with a stand-in for
# `tailscale`: a small proxy run by root that adds the name header, like tailscaled does.
#   tests/e2e_website.sh          (needs Docker on this computer; about a minute)
set -u
here=$(cd "$(dirname "$0")" && pwd); repo=$(dirname "$here")
IMG=server-manager-e2e-website CT=sm-e2e-website-$$
docker build -q -t "$IMG" - >/dev/null <<'DOCKER' || exit 1
FROM ubuntu:24.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq systemd systemd-sysv python3 jq curl iproute2 procps openssh-server sudo ufw fail2ban >/dev/null \
 && systemctl mask systemd-resolved systemd-networkd getty.target console-getty.service systemd-logind >/dev/null 2>&1; true
CMD ["/sbin/init"]
DOCKER
trap 'docker rm -f "$CT" >/dev/null 2>&1' EXIT
docker run -d --name "$CT" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp -v "$repo:/src:ro" "$IMG" >/dev/null || exit 1
docker exec -i "$CT" bash -s <<'INSIDE'
bad=0; ok() { echo "ok   $1"; }; no() { echo "FAIL $1${2:+: $2}"; bad=$(( bad + 1 )); }
check() { local n=$1; shift; if "$@"; then ok "$n"; else no "$n"; fi; }
for i in $(seq 30); do systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded' && break; sleep 0.5; done
B="/opt/server manager"                       # a space in the path must not matter
mkdir -p "$B"; cp -r /src/server-manager.sh /src/lib "$B/"
echo "in_container() { return 1; }" >>"$B/lib/shared/system.sh"       # the audit skips the firewall in a container
cat >/usr/local/bin/tailscale <<'TS'
#!/bin/bash
case "$*" in
  "status --json") echo '{"Self":{"DNSName":"box.tail1.ts.net.","UserID":7},"User":{"7":{"LoginName":"me@example.com"}}}' ;;
  "serve status --json") [[ -f /tmp/served ]] && echo '{"TCP":{"9001":{"HTTPS":true}}}' || echo '{}' ;;
  "serve --bg --https=9001 "*) touch /tmp/served; systemd-run -q --unit=fake-ts /usr/bin/python3 /usr/local/bin/fakets.py "${4##*:}" ;;
  "serve --https=9001 off") rm -f /tmp/served; systemctl stop fake-ts ;;
esac
TS
chmod +x /usr/local/bin/tailscale
cat >/usr/local/bin/fakets.py <<'PY'
import sys, http.client, http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        c = http.client.HTTPConnection("127.0.0.1", int(sys.argv[1])); n = int(self.headers["Content-Length"])
        c.request("POST", self.path, self.rfile.read(n), {"Host": self.headers["Host"], "Origin": self.headers["Origin"], "Tailscale-User-Login": "me@example.com"})
        r = c.getresponse(); b = r.read()
        self.send_response(r.status); self.send_header("Set-Cookie", r.getheader("Set-Cookie") or "x=")
        self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        c = http.client.HTTPConnection("127.0.0.1", int(sys.argv[1]))
        c.request("GET", self.path, headers={"Host": self.headers["Host"], "Tailscale-User-Login": "me@example.com", "Cookie": self.headers.get("Cookie", "")})
        r = c.getresponse(); b = r.read()
        self.send_response(r.status); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(("0.0.0.0", 9001), H).serve_forever()
PY
sm() { ( cd /; export SERVER_MANAGER_UI=plain; set --; source <(sed '/^log "---- session start/,$d; s#^SELF=.*#SELF="$B/server-manager.sh"#' "$B/server-manager.sh"); ui_yesno() { return 0; }; ui_input() { echo "${3:-me}"; }; ui_password() { echo "correct horse 9"; }; ui_msg() { echo "$1: $2"; }; ui_text() { cat; }; eval "$CMD" ); }
get() { curl -s -m 30 -H "Cookie: $COOKIE" -H 'Host: box.tail1.ts.net:9001' "http://127.0.0.1:9001$1"; }

CMD=wb_on sm >/tmp/on.log 2>&1; check "turn on" grep -q 'https://box.tail1.ts.net:9001' /tmp/on.log
systemctl is-active -q server-manager-web.service || { cat /tmp/on.log; journalctl -u server-manager-web -n 20 --no-pager; exit 1; }
sleep 3
COOKIE=""; [[ $(get /api/live) == *'"login"'* ]] && ok "asks to log in" || no "asks to log in"
login() { curl -s -D- -o /dev/null -H 'Host: box.tail1.ts.net:9001' -H 'Origin: https://box.tail1.ts.net:9001' -H 'Content-Type: application/json' -d "{\"user\":\"admin\",\"password\":\"$1\"}" http://127.0.0.1:9001/api/login | tr -d '\r'; }
[[ $(login wrong) == *" 401 "* ]] && ok "wrong password" || no "wrong password"
COOKIE=$(login 'correct horse 9' | sed -n 's/^Set-Cookie: \([^;]*\).*/\1/p'); check "right password" test -n "$COOKIE"
systemctl restart server-manager-web; sleep 5
for f in / /app.css /app.js /icon.svg /home-180.png /home-512.png /noto-sans-thai.woff2 /manifest.webmanifest; do curl -sf -o /dev/null -H 'Host: box.tail1.ts.net:9001' "http://127.0.0.1:9001$f" && ok "page $f" || no "page $f"; done
has() { jq -e "$2" <<<"$(get "$1")" >/dev/null; }
check "live numbers" has /api/live '.cpu >= 0 and .ram_total > 0'
check "sshd settings are read" has /api/topic/security '.data.ssh.passwords | test("yes|no")'
# the reader is locked down: everything the audit says must still be what the menu says
ufw allow 22/tcp >/dev/null; ufw --force enable >/dev/null; ufw status | grep -q '^Status: active' || no "ufw is on in this container"
systemctl start fail2ban; sleep 2
rm -f /run/ufw.lock /run/xtables.lock        # as after a boot
systemctl restart server-manager-web; sleep 2          # forgets the answers from before
check "firewall is on" has /api/topic/security '.data.firewall.active and (.data.firewall.rules | test("22/tcp"))'
check "ports know the firewall" has /api/topic/ports '.data.firewall'
CMD=alerts_enable sm >/dev/null 2>&1; get '/api/topic/alerts?again=1' >/dev/null; sleep 6
[[ $(get '/api/topic/alerts?again=1' | jq .data.enabled) == true ]] && ok "alerts are on" || no "alerts are on"
CMD=alerts_disable sm >/dev/null 2>&1; sleep 6
[[ $(get '/api/topic/alerts?again=1' | jq .data.enabled) == false ]] && ok "alerts are off" || no "alerts are off"
CMD='sec_scan; for i in "${!SEC_IDS[@]}"; do echo "${SEC_IDS[i]} ${SEC_LEVELS[i]} ${SEC_TITLES[i]}"; done' sm >/tmp/audit.menu 2>/dev/null
get /api/topic/security | jq -r '.data.items[] | "\(.id) \(.level) \(.title)"' >/tmp/audit.web
echo "     audit: $(wc -l </tmp/audit.menu) checks"
diff /tmp/audit.menu /tmp/audit.web && [[ -s /tmp/audit.menu ]] && ok "same audit as in the menu" || no "same audit as in the menu"
t0=$(date +%s%N)
for t in system disks services ports procs apps docker dockerdisk databases security alerts backups drive updates logs; do
    a=$(get "/api/topic/$t"); [[ $(jq -r .ok <<<"$a") == true ]] && ok "topic $t" || no "topic $t" "${a:0:200}"
done
echo "     all topics: $(( ($(date +%s%N) - t0) / 1000000 )) ms"
logger -t evil '<script>alert(1)</script> token=hunter2hunter2'
check "a log" has '/api/log?id=system' '.data.lines | length > 0'
a=$(get '/api/log?id=system'); [[ $a == *hunter2* ]] && no "log hides a token" || ok "log hides a token"
[[ $(get '/api/log?id=svc:../../etc/shadow') == *"not found"* ]] && ok "unknown log refused" || no "unknown log refused"
a=$(get /api/state); jq -c . <<<"$a"; jq -e '.level' <<<"$a" >/dev/null && ok "state" || no "state"

# somebody else on this server, with the right name
P=$(sed -n 's/^WB_LOCAL_PORT=//p' /etc/server-manager/web.conf)
useradd -m bob
forge() { curl -s -o /dev/null -w '%{http_code}' -H 'Host: box.tail1.ts.net:9001' -H 'Tailscale-User-Login: me@example.com' "http://127.0.0.1:$P/api/live"; }
export -f forge; export P
[[ $(sudo -u bob --preserve-env=P bash -c "$(declare -f forge); forge") == 403 ]] && ok "a normal user is refused" || no "a normal user is refused"
sudo -u bob python3 -c 'import socket;s=socket.socket(socket.AF_UNIX);s.connect("/run/server-manager-web-read.sock")' 2>/dev/null && no "reader socket closed to others" || ok "reader socket closed to others"
[[ $(ss -ltnH "sport = :$P" | awk '{print $4}') == "127.0.0.1:$P" ]] && ok "only on 127.0.0.1" || no "only on 127.0.0.1"
sudo -u bob cat /etc/server-manager/web.conf >/dev/null 2>&1 && no "settings are private" || ok "settings are private"

[[ $(systemctl show 'server-manager-web-read@1.service' -p ProtectSystem --value) == strict ]] && ok "the reader cannot write outside its folder" || no "the reader cannot write outside its folder"
[[ $(systemctl list-units --state=failed --no-legend --plain | grep -c server-manager) == 0 ]] && ok "no failed units" || no "no failed units" "$(systemctl list-units --state=failed --no-legend --plain)"
n=$(journalctl --no-pager -q | grep -c 'server-manager website reader'); (( n == 0 )) && ok "journal stays quiet" || no "journal stays quiet" "$n lines"
systemd-analyze security server-manager-web.service --no-pager 2>/dev/null | tail -1

id=$(CMD='wb_sessions list' sm | cut -f1); [[ ${#id} == 12 ]] && ok "the menu lists the device" || no "the menu lists the device" "$id"
CMD="wb_sessions kick $id" sm; [[ $(get /api/live) == *'"login"'* ]] && ok "logged out from the menu, at once" || no "logged out from the menu, at once"

# an update moves the folder; the page must come from the new one
cp -r "$B" /opt/new; sed -i 's/^VERSION=.*/VERSION="99.0.0"/' /opt/new/lib/core.sh; echo '/* new */' >>/opt/new/lib/modules/87-website/web/app.css
mv "$B" "$B.prev"; mv /opt/new "$B"
CMD=wb_after_update sm; sleep 1
[[ $(get /app.css) == *'/* new */'* ]] && ok "update serves the new page" || no "update serves the new page"

CMD='wb_off yes' sm
left=$(ls /etc/systemd/system | grep server-manager-web; ls -d /var/lib/server-manager-web /var/lib/server-manager-web/sessions /etc/server-manager/web.conf /run/server-manager-web-read.sock 2>/dev/null; getent passwd server-manager-web)
[[ -z $left ]] && ok "turn off leaves nothing" || no "turn off leaves nothing" "$left"
echo "---- $bad failed"; exit $(( bad > 0 ))
INSIDE
