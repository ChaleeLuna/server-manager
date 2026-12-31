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
test_multi_shares_files() {
    local f M=/src/repository-template-multi
    for f in .gitignore .env.example CLAUDE.md .github/workflows backend/CLAUDE.md backend/Dockerfile backend/start.sh \
             backend/pyproject.toml backend/uv.lock backend/app/db.py backend/app/models.py backend/migrations backend/tests/test_health.py scripts/check-compose.yml; do
        assert_eq "" "$(diff -rq "$A/$f" "$M/$f" 2>&1)" "$f"
    done
    for f in nginx Dockerfile .dockerignore tsconfig.json vite.config.ts src/main.tsx; do
        assert_eq "" "$(diff -rq "$M/frontends/web/$f" "$M/frontends/admin/$f" 2>&1)" "web and admin: $f"
    done
    for f in .dockerignore tsconfig.json vite.config.ts src index.html; do
        assert_eq "" "$(diff -rq "$A/frontend/$f" "$M/frontends/web/$f" 2>&1)" "as in the other templates: $f"
    done
}
test_create_app_offers_both() {
    CONF_DIR=/x STATE_DIR=/x; source /src/lib/modules/47-deploy/config.sh
    assert_contains "${DP_TEMPLATES[*]}" "ChaleeLuna/web-app-template|" "fastapi"
    assert_contains "${DP_TEMPLATES[*]}" "ChaleeLuna/web-app-template-node|" "node"
    assert_contains "${DP_TEMPLATES[*]}" "ChaleeLuna/web-app-template-multi|" "several frontends"
}
[[ ${BASH_SOURCE[0]} == "$0" ]] && run_tests "${1:-}"
