#!/usr/bin/env bash
# repository-template-multi without a backend: does what its AGENTS.md says ("No backend"), then
# runs its checks. Needs Docker; not part of tests/run.sh. From any folder:
#   tests/template_no_backend.sh
set -euo pipefail
src=$(cd "$(dirname "$0")/../repository-template-multi" && pwd)
dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT
cp -R "$src/." "$dir"; cd "$dir"

# without <service...>  - the compose file on stdin without these services
without() { awk -v gone=" $* " '/^[^ ]/ {skip = 0} /^  [^ #]/ {s = $1; sub(/:.*/, "", s); skip = index(gone, " " s " ")} !skip'; }
edit() { local f=$1; shift; "$@" <"$f" >"$f.new"; mv "$f.new" "$f"; }

rm -r backend
edit docker-compose.prod.yml without backend
edit docker-compose.yml without backend db
edit docker-compose.yml sed '/^volumes:/d'
edit docker-compose.prod.yml sed 's#"8080/api/health"#"8080/"#'
grep -q 'backend' docker-compose.prod.yml && { echo "the backend is still there"; exit 1; }
[[ $(grep -c '"8080/"' docker-compose.prod.yml) == 2 ]] || { echo "the labels were not changed"; exit 1; }

scripts/check.sh --fast
