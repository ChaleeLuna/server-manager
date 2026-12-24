# shellcheck shell=bash
# Tiny assert helpers. Each failure increments FAILS and prints why.
FAILS=0
_fail() { echo "    FAIL $1"; FAILS=$(( FAILS + 1 )); }
assert_eq()       { [[ $1 == "$2" ]] || _fail "$3: expected [$1] got [$2]"; }
assert_contains() { [[ $1 == *"$2"* ]] || _fail "$3: [$2] not found in [${1:0:300}]"; }
assert_true()     { local l="$1"; shift; "$@" || _fail "$l: command failed: $*"; }
assert_false()    { local l="$1"; shift; ! "$@" || _fail "$l: command succeeded: $*"; }

# run_tests [name]  - every test_* function (or one) in its own subshell after setup_env
run_tests() {
    local names t n=0 bad=0
    if [[ -n ${1:-} ]]; then
        declare -F "$1" >/dev/null || return 0      # the test lives in another file
        names=$1
    else names=$(declare -F | awk '$3 ~ /^test_/ {print $3}'); fi
    for t in $names; do
        n=$(( n + 1 ))
        if ( setup_env; "$t"; exit $(( FAILS > 0 )) ); then echo "ok   $t"; else echo "FAIL $t"; bad=$(( bad + 1 )); fi
    done
    echo "---- $(( n - bad ))/$n passed"
    (( bad == 0 ))
}
assert_not_contains() { [[ $1 != *"$2"* ]] || _fail "$3: [$2] found in [${1:0:300}]"; }
