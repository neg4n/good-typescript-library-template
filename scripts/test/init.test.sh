#!/usr/bin/env bash
# Tests for the GitHub side of init.sh: a re-run changes nothing, --check
# writes nothing, and package.json keeps what a maintainer set. They run
# against a fake gh that keeps its state in files, so they never reach
# GitHub. Run from the repo root:
#
#   bash scripts/test/init.test.sh
#
# Not part of CI. Run it after you change init.sh.

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
PASSED=0
FAILED=0

# A fake gh. State: $FAKE/repo.json, $FAKE/workflow.json, $FAKE/rulesets.json.
# Every call that writes is appended to $FAKE/writes.
write_fake_gh() {
    cat > "$FAKE/bin/gh" <<'EOF'
#!/usr/bin/env bash
jq_filter=""; method=GET; args=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --jq) jq_filter="$2"; shift ;;
        -X) method="$2"; shift ;;
        -H | --json) shift ;;
        *) args+=("$1") ;;
    esac
    shift
done
out() { if [[ -n "$jq_filter" ]]; then jq -r "$jq_filter"; else cat; fi; }
[[ "$method" == GET ]] || echo "$method ${args[*]}" >> "$FAKE/writes"
case "${args[0]} ${args[1]:-}" in
    "auth status") exit 0 ;;
    "repo view") echo '{"owner":{"login":"acme"},"name":"my-lib","url":"https://github.com/acme/my-lib","visibility":"PUBLIC"}' ;;
    "secret list") exit 0 ;;
    "api user") echo '{"id":1,"login":"alice"}' | out ;;
    "api repos/acme/my-lib")
        if [[ "$method" == PATCH ]]; then
            jq -s '.[0] * .[1]' "$FAKE/repo.json" - > "$FAKE/repo.tmp" && mv "$FAKE/repo.tmp" "$FAKE/repo.json"
        else out < "$FAKE/repo.json"; fi ;;
    "api repos/acme/my-lib/actions/permissions") echo '{"enabled":true}' | out ;;
    "api repos/acme/my-lib/actions/permissions/workflow")
        if [[ "$method" == PUT ]]; then
            echo '{"default_workflow_permissions":"read","can_approve_pull_request_reviews":true}' > "$FAKE/workflow.json"
        else out < "$FAKE/workflow.json"; fi ;;
    "api repos/acme/my-lib/rulesets")
        if [[ "$method" == POST ]]; then echo '[{"name":"Main Branch Protection"}]' > "$FAKE/rulesets.json"
        else out < "$FAKE/rulesets.json"; fi ;;
    *) echo "fake gh: unexpected call: ${args[*]}" >&2; exit 1 ;;
esac
EOF
    chmod +x "$FAKE/bin/gh"
}

# A repository made from the template long ago: squash merges on, no ruleset.
setup_case() {
    CASE=$(mktemp -d)
    export FAKE="$CASE/fake"
    mkdir -p "$FAKE/bin" "$CASE/repo/scripts"
    : > "$FAKE/writes"
    write_fake_gh
    echo '{"has_wiki":true,"has_projects":true,"allow_squash_merge":true,"allow_merge_commit":false,"allow_rebase_merge":true,"delete_branch_on_merge":false,"description":"kept"}' > "$FAKE/repo.json"
    echo '{"default_workflow_permissions":"write","can_approve_pull_request_reviews":false}' > "$FAKE/workflow.json"
    echo '[]' > "$FAKE/rulesets.json"
    export PATH="$FAKE/bin:$BASE_PATH"
    cd "$CASE/repo" || exit 1
    cp "$ROOT/init.sh" init.sh
    # Stands in for scripts/release.sh: prints its arguments and the one-time
    # password it got. A full setup fails, so init.sh starts no release.
    cat > scripts/release.sh <<'EOF'
#!/usr/bin/env bash
# setup [--yes|--github-only|--check]
echo " release.sh $* otp=${NPM_CONFIG_OTP:-none}"
[[ "$*" == setup ]] && exit 1
exit 0
EOF
    chmod +x scripts/release.sh
    echo '{"name":"my-lib","version":"1.2.3","description":"Parses things","homepage":"https://my-lib.dev","bugs":{"url":"https://github.com/old-owner/my-lib/issues"}}' > package.json
    git init -q && git add -A && git -c user.name=t -c user.email=t@t commit -q -m init
}

run() { OUT=$(./init.sh "$@" < /dev/null 2>&1); STATUS=$?; }

pass() { PASSED=$((PASSED + 1)); echo "ok   $CURRENT"; }
check() { # check "<description>" <command...>
    local what="$1"; shift
    if ! "$@"; then
        FAILED=$((FAILED + 1))
        echo "FAIL $CURRENT: $what"
        while IFS= read -r line; do echo "     | $line"; done <<< "$OUT"
        return 1
    fi
}
t() { CURRENT="$1"; setup_case; if "$1"; then pass; fi; cd "$ROOT" || exit 1; rm -rf "$CASE"; }

no_writes() { [[ ! -s "$FAKE/writes" ]]; }
wrote() { grep -qF -- "$1" "$FAKE/writes"; }
setting() { jq -e "$1" "$FAKE/repo.json" > /dev/null; }
package() { jq -e "$1" package.json > /dev/null; }

# --- tests ---------------------------------------------------------------------

test_check_reports_drift_and_writes_nothing() {
    run --check
    check "exit 1" test $STATUS -eq 1 &&
    check "names the setting" grep -q 'allow_squash_merge: true -> false' <<< "$OUT" &&
    check "names the ruleset" grep -q 'Ruleset "Main Branch Protection": missing' <<< "$OUT" &&
    check "names the package.json fields" grep -q 'package.json: bugs, repository would be rewritten' <<< "$OUT" &&
    check "no write to GitHub" no_writes &&
    check "package.json untouched" git diff --quiet -- package.json &&
    check "asks release.sh for a check only" grep -q 'release.sh setup --check' <<< "$OUT"
}

test_run_applies_the_settings() {
    run --skip-npm
    check "exit 0" test $STATUS -eq 0 &&
    check "squash merges off" setting '.allow_squash_merge == false' &&
    check "branches deleted on merge" setting '.delete_branch_on_merge == true' &&
    check "other settings kept" setting '.description == "kept"' &&
    check "workflow token set" wrote "PUT api repos/acme/my-lib/actions/permissions/workflow" &&
    check "ruleset created" wrote "POST api repos/acme/my-lib/rulesets" &&
    check "GitHub side of releases only" grep -q 'release.sh setup --github-only' <<< "$OUT"
}

test_second_run_changes_nothing() {
    run --skip-npm
    : > "$FAKE/writes"
    run --skip-npm
    check "exit 0" test $STATUS -eq 0 &&
    check "no write to GitHub" no_writes &&
    check "says so" grep -q 'Repository settings already configured' <<< "$OUT" &&
    run --check &&
    check "check passes" test $STATUS -eq 0
}

test_package_json_keeps_what_the_maintainer_set() {
    run --skip-npm
    check "name kept" package '.name == "my-lib"' &&
    check "description kept" package '.description == "Parses things"' &&
    check "own homepage kept" package '.homepage == "https://my-lib.dev"' &&
    check "GitHub links follow the repository" package '.bugs.url == "https://github.com/acme/my-lib/issues"' &&
    check "repository set" package '.repository.url == "git+https://github.com/acme/my-lib.git"'
}

test_package_json_with_other_formatting_is_left_alone() {
    echo '{"name":"my-lib","repository":{"type":"git","url":"git+https://github.com/acme/my-lib.git"},"homepage":"https://my-lib.dev","bugs":{"url":"https://github.com/acme/my-lib/issues"}}' > package.json
    git -c user.name=t -c user.email=t@t commit -q -am compact
    run --skip-npm
    check "says so" grep -q 'package.json already initialized' <<< "$OUT" &&
    check "file untouched" git diff --quiet -- package.json
}

test_older_release_script_is_never_run_with_new_flags() {
    printf '#!/usr/bin/env bash\necho " release.sh $*"\n' > scripts/release.sh
    run --check
    check "check does not run it" test "$(grep -c ' release.sh setup' <<< "$OUT")" -eq 0 &&
    check "check reports it" grep -q 'scripts/release.sh is missing or older than init.sh' <<< "$OUT" &&
    run --skip-npm &&
    check "run does not run it" test "$(grep -c ' release.sh setup' <<< "$OUT")" -eq 0 &&
    check "run warns" grep -q 'scripts/release.sh is missing or older than init.sh' <<< "$OUT"
}

test_otp_reaches_the_npm_setup_through_the_environment() {
    run --otp 123456
    check "setup got it, and not as an argument" grep -q ' release.sh setup otp=123456' <<< "$OUT" &&
    run --otp=123456 &&
    check "the = form works" grep -q ' release.sh setup otp=123456' <<< "$OUT"
}

test_otp_from_the_environment_reaches_the_npm_setup() {
    export NPM_CONFIG_OTP=123456
    run
    unset NPM_CONFIG_OTP
    check "setup got it" grep -q ' release.sh setup otp=123456' <<< "$OUT"
}

# --- run -------------------------------------------------------------------------

export BASE_PATH="$PATH"
command -v jq > /dev/null || { echo "jq is required"; exit 1; }

for test_name in $(declare -F | awk '{print $3}' | grep '^test_'); do
    t "$test_name"
done

echo
echo "$PASSED passed, $FAILED failed"
[[ $FAILED -eq 0 ]]
