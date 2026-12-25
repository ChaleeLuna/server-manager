# shellcheck shell=bash
# =============================================================================
#  44-docker/ports.sh - published ports that other machines can reach: Docker
#  opens them itself, so ufw does not block them
# =============================================================================

# dk_open_ports  - "<container>\t<host ip>:<port> -> <container port>" per port bound
# outside 127.0.0.1 / ::1; 1 + the docker error when Docker does not answer
dk_open_ports() {
    local n ports e host list
    list=$(docker ps --format '{{.Names}}|{{.Ports}}' 2>&1) || { echo "$list"; return 1; }
    while IFS='|' read -r n ports; do
        [[ -n $ports ]] || continue
        while IFS= read -r e; do
            [[ $e == *"->"* ]] || continue
            host=${e%%->*}
            case ${host%:*} in 127.0.0.1|"[::1]"|::1) continue ;; esac
            printf '%s\t%s -> %s\n' "$n" "$host" "${e#*->}"
        done < <(sed 's/, /\n/g' <<<"$ports")
    done <<<"$list"
}

# dk_ports_text  - the Open ports screen
dk_ports_text() {
    local o; o=$(dk_open_ports) || { echo "Could not ask Docker:"; echo "$o"; return; }
    if [[ -z $o ]]; then echo "No container is reachable from outside. Good."; return; fi
    echo "Docker opens these ports itself - ufw does not block them."
    echo "Anyone who can reach this server can reach them:"
    echo
    awk -F'\t' '{printf "  %-28s %s\n", $1, $2}' <<<"$o"
    echo
    echo "To fix: bind to this server only - in the compose file:"
    echo '  ports: ["127.0.0.1:8080:80"]'
    echo "or remove ports and put the app online with Deploy"
    echo "(Cloudflare / Tailscale)."
}
