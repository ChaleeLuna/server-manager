#!/usr/bin/env bash
# Every check of this repo. Needs only Docker (compose 2.24.4+) and bash.
#   scripts/check.sh          everything
#   scripts/check.sh --fast   without the known-vulnerability lookups
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

PIP_AUDIT=pip-audit@2.10.1
project="check-$$"
out=$(mktemp -d)
stack() { docker compose -p "$project" -f docker-compose.prod.yml -f scripts/check-compose.yml "$@"; }
cleanup() {
    stack down -v --rmi local >/dev/null 2>&1
    docker image rm -f "$project-web" "$project-api" >/dev/null 2>&1
    rm -rf "$out"
}
trap cleanup EXIT

rules() {       # what server-manager and running next to other apps ask for
    local bad=0
    docker compose -f docker-compose.yml config -q && docker compose -f docker-compose.prod.yml config -q || bad=1
    if grep -nE '^ *(ports|container_name|network_mode):|^name:|^ *- *"?\./' docker-compose.prod.yml; then
        echo "docker-compose.prod.yml: remove the line(s) above (AGENTS.md, Rules)"; bad=1
    fi
    grep -q 'api\.internal' docker-compose.prod.yml && grep -q 'http://api\.internal:8000' frontend/nginx/default.conf ||
        { echo "the backend must be reached as api.internal"; bad=1; }
    return $bad
}
frontend() { docker build --target test -t "$project-web" frontend; }
backend()  { docker build --target test -t "$project-api" backend; }
audit_frontend() { docker run --rm "$project-web" npm audit --audit-level=high; }
audit_backend() {
    if [[ -f backend/package-lock.json ]]; then docker run --rm "$project-api" npm audit --audit-level=high; return; fi
    docker run --rm "$project-api" sh -c "uv export -q --frozen --no-emit-project -o /tmp/r.txt &&
        uv tool run -q $PIP_AUDIT --disable-pip --require-hashes -r /tmp/r.txt"
}
get() { stack exec -T frontend wget -q -T 5 -O - "http://127.0.0.1:8080$1"; }
run_stack() {
    stack build && stack up -d --wait --wait-timeout 90 || { stack logs --tail 30; return 1; }
    local health; health=$(get /api/health)
    echo "/api/health: $health"
    [[ $health == '{"status":"ok","database":"ok"}' ]] || { stack logs --tail 30; return 1; }
    [[ $(get /) == *'id="root"'* && $(get /some/page) == *'id="root"'* ]] || { echo "the page is missing"; return 1; }
}

failed=0
# together <name...>  - runs the checks at the same time, then prints each result
together() {
    local name pids=() i=0
    for name in "$@"; do "$name" >"$out/$name" 2>&1 & pids+=($!); done
    for name in "$@"; do
        if wait "${pids[$i]}"; then echo "ok    $name"
        else echo "FAIL  $name"; tail -n 40 "$out/$name" | sed 's/^/      /'; failed=1; fi
        i=$((i + 1))
    done
}
together rules frontend backend run_stack
[[ ${1:-} == --fast || $failed == 1 ]] || together audit_frontend audit_backend
exit "$failed"
