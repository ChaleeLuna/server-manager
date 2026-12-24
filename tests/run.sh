#!/usr/bin/env bash
# Runs every tests/*_test.sh in a Debian container:  tests/run.sh [test_name]
set -e
here=$(cd "$(dirname "$0")" && pwd)
repo=$(dirname "$here")
docker build -q -t server-manager-test "$here" >/dev/null
exec docker run --rm -v "$repo:/src:ro" server-manager-test bash -c '
    rc=0
    for f in /src/tests/*_test.sh; do bash "$f" "$1" || rc=1; done
    exit $rc' _ "${1:-}"
