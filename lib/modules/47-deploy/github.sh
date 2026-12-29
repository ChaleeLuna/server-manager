# shellcheck shell=bash
# =============================================================================
#  47-deploy/github.sh - the GitHub API calls of Create app: repo from a template,
#  Dependabot alerts, runner token, first run. The token is only ever in DP_GH_TOKEN,
#  a local variable of dp_create_app: not exported, saved, logged or on a command line.
# =============================================================================

DP_GH_API=https://api.github.com

# dp_gh_api METHOD PATH [json]  - reply in DP_GH_REPLY, status in DP_GH_CODE (call it
# directly, not in $(...)); 0 on 2xx, else 1 + DP_GH_ERROR
dp_gh_api() {
    local m=$1 path=$2 body=${3:-} out need args=()
    DP_GH_REPLY="" DP_GH_CODE="" DP_GH_ERROR=""
    DP_GH_HEADERS=$(mktemp) || { DP_GH_ERROR="could not write a temporary file"; return 1; }
    args=(-sS -m 30 -X "$m" -D "$DP_GH_HEADERS" -w '\n%{http_code}'
          -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28')
    if [[ -n $body ]]; then
        out=$(printf '%s' "$body" | curl "${args[@]}" --header @<(printf 'Authorization: Bearer %s\n' "$DP_GH_TOKEN") \
            -H 'Content-Type: application/json' --data @- "$DP_GH_API$path" 2>/dev/null)
    else
        out=$(curl "${args[@]}" --header @<(printf 'Authorization: Bearer %s\n' "$DP_GH_TOKEN") "$DP_GH_API$path" 2>/dev/null)
    fi
    need=$(tr -d '\r' <"$DP_GH_HEADERS" | sed -nE 's/^x-accepted-github-permissions: *//Ip' | tail -n1)
    rm -f "$DP_GH_HEADERS"
    DP_GH_CODE=${out##*$'\n'} DP_GH_REPLY=${out%$'\n'*}
    case $DP_GH_CODE in
        2??)    return 0 ;;
        401)    DP_GH_ERROR="GitHub does not accept the token (expired, or not copied whole)" ;;
        ""|000) DP_GH_ERROR="no answer from GitHub" ;;
        *)      DP_GH_ERROR=$(jq -r '.message // empty' <<<"$DP_GH_REPLY" 2>/dev/null)
                DP_GH_ERROR="GitHub said ${DP_GH_CODE}: ${DP_GH_ERROR:-no reason given}"
                [[ $DP_GH_CODE == 403 && -n $need ]] && DP_GH_ERROR+=" - the token needs the permission $need" ;;
    esac
    return 1
}

_dp_gh_get() { jq -r "$1" <<<"$DP_GH_REPLY" 2>/dev/null; }

# dp_gh_login  - DP_GH_LOGIN = the account the token belongs to
dp_gh_login() {
    DP_GH_LOGIN=""
    dp_gh_api GET /user || return 1
    DP_GH_LOGIN=$(_dp_gh_get '.login // empty')
    dp_valid_repo "$DP_GH_LOGIN/x" || { DP_GH_ERROR="GitHub did not say whose token this is"; return 1; }
}

# dp_gh_repo <owner/name>  - 0 = exists, DP_GH_FROM = the template it was made from (or
# empty); 1 = no such repo; 2 = error (DP_GH_ERROR)
dp_gh_repo() {
    DP_GH_FROM=""
    if dp_gh_api GET "/repos/$1"; then DP_GH_FROM=$(_dp_gh_get '.template_repository.full_name // empty'); return 0; fi
    [[ $DP_GH_CODE == 404 ]] && return 1
    return 2
}

# dp_gh_template_ok <owner/name>  - the token can read it and it is a template
dp_gh_template_ok() {
    if ! dp_gh_api GET "/repos/$1"; then
        [[ $DP_GH_CODE == 404 ]] && DP_GH_ERROR="the token cannot see $1 - give it access to all repositories"
        return 1
    fi
    [[ $(_dp_gh_get .is_template) == true ]] || { DP_GH_ERROR="$1 is not marked as a template on GitHub"; return 1; }
}

# dp_gh_create <template> <owner/name>  - private repo; waits until its main branch is there
dp_gh_create() {
    local i
    dp_gh_api POST "/repos/$1/generate" "$(jq -nc --arg o "${2%/*}" --arg n "${2#*/}" \
        '{owner: $o, name: $n, private: true, include_all_branches: false}')" || return 1
    log "deploy: GitHub repo $2 made from $1"
    for (( i = 0; i < 20; i++ )); do       # a repo this new can answer 403 or 404 for a while
        dp_gh_api GET "/repos/$2/branches/main" && return 0
        _dp_poll_sleep 2
    done
    DP_GH_ERROR="the repo was made, but its files cannot be read yet ($DP_GH_ERROR)"; return 1
}

# dp_gh_runner_token <owner/name>  - DP_GH_REG = a runner registration token (1 hour)
dp_gh_runner_token() {
    DP_GH_REG=""
    dp_gh_api POST "/repos/$1/actions/runners/registration-token" || return 1
    DP_GH_REG=$(_dp_gh_get '.token // empty')
    [[ -n $DP_GH_REG ]] || { DP_GH_ERROR="GitHub gave no runner token"; return 1; }
}

# dp_gh_last_run <owner/name>  - DP_GH_RUN = "<status> <conclusion> <url>" of the newest deploy run
dp_gh_last_run() {
    DP_GH_RUN=""
    dp_gh_api GET "/repos/$1/actions/workflows/deploy.yml/runs?per_page=1" || return 1
    DP_GH_RUN=$(_dp_gh_get '.workflow_runs[0] // empty | "\(.status) \(.conclusion // "-") \(.html_url // "")"')
}

# dp_gh_cancel_waiting <owner/name>  - cancels the newest deploy run if no runner has it yet, and
# waits until it is over. GitHub reads the repo variables when a run is made, so the run made
# with the repo does not know a variable that was added after it.
dp_gh_cancel_waiting() {
    local i asked=""
    for (( i = 0; i < 20; i++ )); do
        if ! dp_gh_last_run "$1"; then
            [[ $DP_GH_CODE == 404 ]] || return 1         # a new repo: workflow not known yet
        fi
        case $DP_GH_RUN in
            "")                       (( i < 5 )) || return 0 ;;     # it can show up a little late
            completed*|in_progress*)  return 0 ;;
            *)  if [[ -z $asked ]]; then
                    dp_gh_api POST "/repos/$1/actions/runs/${DP_GH_RUN##*/}/cancel" ||
                        [[ $DP_GH_CODE == 409 ]] || return 1         # 409 = it just ended
                    asked=1
                fi ;;
        esac
        _dp_poll_sleep 2
    done
    DP_GH_ERROR="the waiting run could not be cancelled in time"; return 1
}

# dp_gh_start_deploy <owner/name>  - uses the run that already waits for the runner, or starts one
dp_gh_start_deploy() {
    dp_gh_last_run "$1" || return 1
    [[ -n $DP_GH_RUN && $DP_GH_RUN != completed* ]] && return 0
    dp_gh_api POST "/repos/$1/actions/workflows/deploy.yml/dispatches" '{"ref":"main"}'
}

# ---- lists to choose from (Add app, Edit app) ------------------------------------------
_dp_uri() { jq -rn --arg v "$1" '$v | split("/") | map(@uri) | join("/")'; }

# dp_gh_repos  - DP_GH_REPOS = "<owner/name> TAB <private|public> TAB <last push> TAB <template>"
# per repo the token sees, newest push first (at most 500, no archived ones)
dp_gh_repos() {
    local after="" i q
    DP_GH_REPOS=""
    q='query($c:String){viewer{repositories(first:100,after:$c,affiliations:[OWNER,COLLABORATOR,ORGANIZATION_MEMBER],ownerAffiliations:[OWNER,COLLABORATOR,ORGANIZATION_MEMBER],orderBy:{field:PUSHED_AT,direction:DESC}){pageInfo{hasNextPage endCursor} nodes{nameWithOwner isPrivate isArchived pushedAt templateRepository{nameWithOwner}}}}}'
    for (( i = 0; i < 5; i++ )); do
        dp_gh_api POST /graphql "$(jq -nc --arg q "$q" --arg c "$after" \
            '{query: $q, variables: {c: (if $c == "" then null else $c end)}}')" || return 1
        if [[ $(_dp_gh_get '.data.viewer.repositories.nodes | type') != array ]]; then
            DP_GH_ERROR="GitHub gave no list of repos: $(_dp_gh_get '.errors[0].message // "no reason given"')"; return 1
        fi
        DP_GH_REPOS+=$(_dp_gh_get '.data.viewer.repositories.nodes[] | select(. != null and (.isArchived | not))
            | [.nameWithOwner, (if .isPrivate then "private" else "public" end), (.pushedAt // "")[:10],
               (.templateRepository.nameWithOwner // "")] | @tsv')$'\n'
        [[ $(_dp_gh_get .data.viewer.repositories.pageInfo.hasNextPage) == true ]] || break
        after=$(_dp_gh_get .data.viewer.repositories.pageInfo.endCursor)
    done
    return 0
}

# dp_gh_branches <owner/name>  - DP_GH_BRANCHES = one per line, the default branch first
dp_gh_branches() {
    local def
    DP_GH_BRANCHES=""
    dp_gh_api GET "/repos/$1" || return 1
    def=$(_dp_gh_get '.default_branch // empty')
    dp_gh_api GET "/repos/$1/branches?per_page=100" || return 1
    DP_GH_BRANCHES=$( { [[ -z $def ]] || echo "$def"; _dp_gh_get '.[].name' | grep -vxF -- "$def"; } )
}

# dp_gh_compose_files <owner/name> <branch>  - DP_GH_FILES = the compose files, the tool's
# default name first, then the ones nearest to the top folder
dp_gh_compose_files() {
    DP_GH_FILES=""
    dp_gh_api GET "/repos/$1/git/trees/$(jq -rn --arg v "$2" '$v | @uri')?recursive=1" || return 1
    DP_GH_FILES=$(_dp_gh_get '[.tree[] | select(.type == "blob") | .path | select(test("(^|/)(docker-)?compose[^/]*[.]ya?ml$"))]
        | sort_by(. != "docker-compose.prod.yml", (split("/") | length), .)[]')
}

# dp_gh_file <owner/name> <branch> <path> <folder>  - saves the file at the same path in <folder>
dp_gh_file() {
    dp_gh_api GET "/repos/$1/contents/$(_dp_uri "$3")?ref=$(jq -rn --arg v "$2" '$v | @uri')" || return 1
    mkdir -p "$(dirname "$4/$3")" && _dp_gh_get '.content // empty' | base64 -d >"$4/$3" 2>/dev/null
}
