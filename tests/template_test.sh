#!/usr/bin/env bash
# The two repository templates: files that do not depend on the backend must be the same
source /src/tests/assert.sh
setup_env() { A=/src/repository-template B=/src/repository-template-node; }

test_shared_files_are_the_same() {
    local f
    for f in frontend scripts .github/workflows AGENTS.md CLAUDE.md backend/CLAUDE.md .gitignore .env.example; do
        assert_eq "" "$(diff -rq "$A/$f" "$B/$f" 2>&1)" "$f"
    done
}
test_each_template_describes_its_backend() {
    local t; for t in "$A" "$B"; do assert_true "$t" test -s "$t/backend/AGENTS.md"; done
}
test_create_app_offers_both() {
    CONF_DIR=/x STATE_DIR=/x; source /src/lib/modules/47-deploy/config.sh
    assert_contains "${DP_TEMPLATES[*]}" "ChaleeLuna/web-app-template|" "fastapi"
    assert_contains "${DP_TEMPLATES[*]}" "ChaleeLuna/web-app-template-node|" "node"
    assert_contains "${DP_TEMPLATES[*]}" "ChaleeLuna/web-app-template-multi|" "several frontends"
}
[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
