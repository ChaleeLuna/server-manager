#!/usr/bin/env bash
# Every check of this repo. Needs only Docker (compose 2.24.4+) and bash.
#   scripts/check.sh          everything
#   scripts/check.sh --fast   without the known-vulnerability lookups
# Works on every folder in frontends/, and without backend/ when it was removed.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

PIP_AUDIT=pip-audit@2.10.1
project="check-$$"
out=$(mktemp -d)
sites=(); [[ -d frontends/web ]] && sites=(web)               # the main one first
for d in frontends/*/; do d=$(basename "$d"); [[ $d == web ]] || sites+=("$d"); done
api=""; [[ -d backend ]] && api=1

# what server-manager adds on the server: the first frontend is public here, the others private
{ echo "services:"
  mode=public
  for s in "${sites[@]}"; do printf '  %s:\n    environment: { FRONTEND_ACCESS: "%s" }\n' "$s" "$mode"; mode=private; done
} >"$out/access.yml"

stack() { docker compose -p "$project" --project-directory . -f docker-compose.prod.yml ${api:+-f scripts/check-compose.yml} -f "$out/access.yml" "$@"; }
cleanup() {
    docker rm -f "$project-unset" >/dev/null 2>&1
    stack down -v --rmi local >/dev/null 2>&1
    for s in "${sites[@]}" api; do docker image rm -f "$project-test-$s" >/dev/null 2>&1; done
    rm -rf "$out"
}
trap cleanup EXIT

rules() {       # what server-manager and running next to other apps ask for
    local bad=0 s labelled
    docker compose -f docker-compose.yml config -q && docker compose -f docker-compose.prod.yml config -q || bad=1
    if grep -nE '^ *(ports|container_name|network_mode):|^name:|^ *- *"?\./' docker-compose.prod.yml; then
        echo "docker-compose.prod.yml: remove the line(s) above (AGENTS.md, Rules)"; bad=1
    fi
    labelled=$(docker compose -f docker-compose.prod.yml config | awk '
        /^[^ ]/ {top = $1} top == "services:" && /^  [^ ]/ {s = $1; sub(/:$/, "", s)}
        top == "services:" && /server-manager\.frontend:/ {print s}' | sort | xargs)
    if [[ $labelled != "$(printf '%s\n' "${sites[@]}" | sort | xargs)" ]]; then
        echo "folders in frontends/: ${sites[*]}; services with the label server-manager.frontend: $labelled"
        echo "each folder needs a service of the same name with the label, and the other way round"; bad=1
    fi
    for s in "${sites[@]}"; do
        [[ $s =~ ^[a-z][a-z0-9-]{0,30}$ ]] || { echo "frontends/$s: use small letters, digits and -, at most 31"; bad=1; }
        cmp -s "frontends/$s/nginx/default.conf.template" "frontends/${sites[0]}/nginx/default.conf.template" ||
            echo "note: the nginx settings of $s and ${sites[0]} differ"
        grep -q 'http://api\.internal:8000' "frontends/$s/nginx/default.conf.template" ||
            { echo "$s: the backend must be reached as api.internal"; bad=1; }
    done
    [[ -z $api ]] || grep -q 'api\.internal' docker-compose.prod.yml || { echo "the backend needs the alias api.internal"; bad=1; }
    return $bad
}
backend() { docker build --target test -t "$project-test-api" backend; }
audit_backend() {
    if [[ -f backend/package-lock.json ]]; then docker run --rm "$project-test-api" npm audit --audit-level=high; return; fi
    docker run --rm "$project-test-api" sh -c "uv export -q --frozen --no-emit-project -o /tmp/r.txt &&
        uv tool run -q $PIP_AUDIT --disable-pip --require-hashes -r /tmp/r.txt"
}
tests=() audits=()
for s in "${sites[@]}"; do
    eval "frontend_$s() { docker build --target test -t '$project-test-$s' 'frontends/$s'; }
          audit_$s() { docker run --rm '$project-test-$s' npm audit --audit-level=high; }"
    tests+=("frontend_$s") audits+=("audit_$s")
done
[[ -z $api ]] || { tests+=(backend) audits+=(audit_backend); }

# get <service> <path>  - the page; code <service> <path>  - only its status
get()  { stack exec -T "$1" curl -s -m 5 --path-as-is "http://127.0.0.1:8080$2"; }
code() { stack exec -T "$1" curl -s -o /dev/null -w '%{http_code}' -m 5 --path-as-is "http://127.0.0.1:8080$2"; }
run_stack() {
    local s health bad=0 say=$out/problems
    : >"$say"
    stack build && stack up -d --wait --wait-timeout 90 || { stack logs --tail 30; return 1; }
    for s in "${sites[@]}"; do
        [[ $(get "$s" /) == *'id="root"'* && $(get "$s" /some/page) == *'id="root"'* ]] || { echo "$s: the page is missing" >>"$say"; bad=1; }
        [[ -n $api ]] || continue
        health=$(get "$s" /api/health)
        [[ $health == '{"status":"ok","database":"ok"}' ]] || { echo "$s: /api/health answers $health" >>"$say"; bad=1; }
    done
    [[ -z $api ]] || internal_is_closed >>"$say" || bad=1
    (( bad == 0 )) || { stack logs --tail 5; cat "$say"; }
    return $bad
}
internal_is_closed() {      # /api/internal answers through a private frontend only
    local p s bad=0 c
    for p in /api/internal/hello /api/%69nternal/hello /api//internal/hello /API/INTERNAL/hello /api/x/..%2finternal/hello /api/internal; do
        c=$(code "${sites[0]}" "$p"); [[ $c == 404 ]] || { echo "public ${sites[0]}: $p answers $c, not 404"; bad=1; }
    done
    for s in "${sites[@]:1}"; do
        [[ $(get "$s" /api/internal/hello) == '{"message":"internal"}' ]] || { echo "private $s: /api/internal/hello does not answer"; bad=1; }
    done
    # started by hand, without a mode: closed. The same image and network as the first frontend
    c=$(stack ps -q "${sites[0]}")
    docker run -d --name "$project-unset" --network "${project}_default" "$(docker inspect -f '{{.Image}}' "$c")" >/dev/null
    for _ in 1 2 3 4 5 6 7 8 9 10; do docker exec "$project-unset" curl -sf -o /dev/null http://127.0.0.1:8080/ && break; sleep 0.5; done
    c=$(docker exec "$project-unset" curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/api/internal/hello)
    [[ $c == 404 ]] || { echo "without FRONTEND_ACCESS: answers $c, not 404"; bad=1; }
    return $bad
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
together rules "${tests[@]}" run_stack
[[ ${1:-} == --fast || $failed == 1 ]] || together "${audits[@]}"
exit "$failed"
