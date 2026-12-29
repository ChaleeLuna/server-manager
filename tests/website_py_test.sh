#!/usr/bin/env bash
# Tests for lib/modules/87-website/server.py - run with tests/run.sh (Docker)
[[ -z ${1:-} ]] || exit 0            # one bash test was asked for: not here
cd /tmp && exec python3 -B /src/tests/website/test_server.py 2>&1
