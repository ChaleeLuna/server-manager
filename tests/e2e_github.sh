#!/usr/bin/env bash
# End-to-end: a v0.9.0 install updates itself from the real GitHub release.
# Needs internet. Not part of tests/run.sh. Run:
#   docker run --rm -v "$PWD:/src:ro" server-manager-test bash /src/tests/e2e_github.sh
# shellcheck disable=SC1091
source /src/tests/selfupdate_test.sh

test_e2e_update_from_github() {
    unset SERVER_MANAGER_RELEASE_API
    sed -i 's/^VERSION=.*/VERSION="0.9.0"/' "$BASE_DIR/lib/core.sh"; VERSION=0.9.0
    assert_true "latest release found" release_fetch
    ANSWER=0 tool_update
    assert_eq "$REL_VERSION" "$(_ver "$BASE_DIR")" "installed the latest release"
    assert_eq "0.9.0" "$(_ver "$(su_prev_dir)")" "old version kept"
    assert_contains "$(cat "$LOG_FILE")" "tool updated v0.9.0 -> v$REL_VERSION" "logged"
    assert_eq "0" "$(find "$BASE_DIR" -perm /022 | wc -l)" "no group/other-writable files"
}

run_tests test_e2e_update_from_github
