#!/usr/bin/env bash
# Runs the tests in a Debian container:  tests/run.sh [test_name]
set -e
here=$(cd "$(dirname "$0")" && pwd)
repo=$(dirname "$here")
docker build -q -t server-manager-test "$here" >/dev/null
exec docker run --rm -v "$repo:/src:ro" server-manager-test bash /src/tests/selfupdate_test.sh "$@"
