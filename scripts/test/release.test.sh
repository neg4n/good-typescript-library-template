#!/usr/bin/env bash
# Tests for scripts/release.sh. They run against fake gh, npm, pnpm and git
# (scripts/test/fake-bin.sh) in a temporary repo, so they never reach GitHub
# or npm. Run from the repo root:
#
#   bash scripts/test/release.test.sh
#
# Not part of CI. Run it after you change scripts/release.sh.

# Expected output contains literal backticks, so single quotes are intended.
# shellcheck disable=SC2016

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SCRIPT="$ROOT/scripts/release.sh"
FAKE_BIN="$ROOT/scripts/test/fake-bin.sh"
PASSED=0
FAILED=0
REPO="acme/my-lib"

# --- helpers -------------------------------------------------------------------

# Fresh repo dir, fake state dir and PATH for one test.
setup_case() {
    CASE=$(mktemp -d)
    export FAKE="$CASE/fake"
    mkdir -p "$FAKE/bin" "$FAKE/registry" "$FAKE/npm/view" "$FAKE/npm/trust" "$FAKE/npm/collaborators" "$FAKE/gh/tags" "$FAKE/gh/releases"
    : > "$FAKE/calls"
    for tool in gh npm pnpm git curl; do ln -s "$FAKE_BIN" "$FAKE/bin/$tool"; done
    echo "$REPO" > "$FAKE/gh-repo"
    export PATH="$FAKE/bin:$BASE_PATH"
    export GITHUB_REPOSITORY="$REPO" GITHUB_SHA="abc123"
    export GITHUB_OUTPUT="$CASE/output" GITHUB_STEP_SUMMARY="$CASE/summary"
    : > "$GITHUB_OUTPUT"; : > "$GITHUB_STEP_SUMMARY"
    unset MODE STAGED_PACKAGES GITHUB_WORKFLOW_REF GITHUB_ACTIONS FOLLOWUP_ATTEMPT NPM_CONFIG_OTP
    mkdir -p "$CASE/repo/.github/workflows"
    cd "$CASE/repo" || exit 1
    cat > .github/workflows/release.yml <<'EOF'
jobs:
  publish:
    environment: npm-publish
    permissions:
      id-token: write
EOF
    echo 'jobs: {}' > .github/workflows/test.yml
    single_package "1.0.0"
}

single_package() {
    jq -n --arg v "$1" --arg r "git+https://github.com/$REPO.git" \
        '{name: "my-lib", version: $v, repository: {type: "git", url: $r}}' > package.json
}

run() { OUT=$("$SCRIPT" "$@" < /dev/null 2>&1); STATUS=$?; }

pass() { PASSED=$((PASSED + 1)); echo "ok   $CURRENT"; }
failcase() {
    FAILED=$((FAILED + 1))
    echo "FAIL $CURRENT: $1"
    while IFS= read -r line; do echo "     | $line"; done <<< "$OUT"
}

check() { # check "<description>" <command...>
    local what="$1"; shift
    if ! "$@"; then failcase "$what"; return 1; fi
}

t() { CURRENT="$1"; setup_case; if "$1"; then pass; fi; cd "$ROOT" || exit 1; rm -rf "$CASE"; }

called() { grep -qF -- "$1" "$FAKE/calls"; }
not_called() { ! called "$1"; }

# --- guard ---------------------------------------------------------------------

test_guard_downgrades_to_none_when_tag_exists() {
    export MODE=publish
    echo '["0.0.0-stage","0.0.0"]' > "$FAKE/npm/view/my-lib"
    touch "$FAKE/gh/tags/v1.0.0"
    run guard
    check "exit 0" test $STATUS -eq 0 &&
    check "mode=none" grep -qx 'mode=none' "$GITHUB_OUTPUT" &&
    check "summary names the version" grep -q 'my-lib@1.0.0` was already staged (tag exists)' "$GITHUB_STEP_SUMMARY"
}

test_guard_keeps_publish_without_tag() {
    export MODE=publish
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    run guard
    check "mode=publish" grep -qx 'mode=publish' "$GITHUB_OUTPUT"
}

test_guard_passes_version_mode_through() {
    export MODE=version
    run guard
    check "mode=version" grep -qx 'mode=version' "$GITHUB_OUTPUT" &&
    check "no npm call" not_called "npm view"
}

test_guard_fails_when_tag_check_errors() {
    export MODE=publish
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    echo "gh: Bad credentials (HTTP 401)" > "$FAKE/gh/api-error"
    run guard
    check "exit 1" test $STATUS -eq 1 &&
    check "no mode written" test ! -s "$GITHUB_OUTPUT"
}

# --- sync ----------------------------------------------------------------------

write_changelog() {
    printf '%s\n' "# my-lib" "" "## 1.0.0" "" "### Major Changes" "" "- Parse empty input." "" "## 0.0.0" "" "- First." > CHANGELOG.md
}

test_sync_creates_tag_and_staged_release() {
    write_changelog
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    export STAGED_PACKAGES='[{"name":"my-lib","version":"1.0.0"}]'
    run sync
    check "exit 0" test $STATUS -eq 0 &&
    check "tag points at GITHUB_SHA" grep -qx abc123 "$FAKE/gh/tags/v1.0.0" &&
    check "release has the staged note" grep -q 'is staged on npm, not live until a maintainer approves it (`pnpm stage approve`)' "$FAKE/gh/releases/v1.0.0" &&
    check "release has the changelog entry" grep -q 'Parse empty input.' "$FAKE/gh/releases/v1.0.0" &&
    check "release excludes the older entry" not_grep '- First.' "$FAKE/gh/releases/v1.0.0"
}

not_grep() { ! grep -qF -- "$1" "$2"; }

test_sync_removes_note_once_live() {
    write_changelog
    echo '["0.0.0","1.0.0"]' > "$FAKE/npm/view/my-lib"
    touch "$FAKE/gh/tags/v1.0.0"
    printf '%s\n' "> [!NOTE]" "> \`my-lib@1.0.0\` is staged on npm, not live until a maintainer approves it (\`pnpm stage approve\`)." \
        "<!-- release.sh: staged, not live -->" "" "### Major Changes" "" "- Parse empty input." > "$FAKE/gh/releases/v1.0.0"
    run sync
    check "exit 0" test $STATUS -eq 0 &&
    check "release edited" called "gh release edit v1.0.0" &&
    check "note removed" not_grep 'not live' "$FAKE/gh/releases/v1.0.0" &&
    check "changelog kept" grep -q 'Parse empty input.' "$FAKE/gh/releases/v1.0.0" &&
    check "body starts with the changelog" test "$(head -1 "$FAKE/gh/releases/v1.0.0")" == "### Major Changes"
}

# Real history: 0.0.0, the bump to 1.0.0, then a later commit at 1.0.0.
commit_versions() {
    local g=(env PATH="$BASE_PATH" git -c user.name=t -c user.email=t@t -c commit.gpgsign=false)
    "${g[@]}" init -q .
    single_package "0.0.0"; "${g[@]}" add package.json; "${g[@]}" commit -qm v0
    single_package "1.0.0"; "${g[@]}" add package.json; "${g[@]}" commit -qm v1
    BUMP=$("${g[@]}" rev-parse HEAD)
    jq '.description = "later"' package.json > p.tmp && mv p.tmp package.json
    "${g[@]}" add package.json; "${g[@]}" commit -qm later
}

test_sync_heals_missing_tag_for_live_version() {
    write_changelog
    commit_versions
    echo '["0.0.0","1.0.0"]' > "$FAKE/npm/view/my-lib"
    run sync
    check "exit 0" test $STATUS -eq 0 &&
    check "tag points at the version bump, not GITHUB_SHA" grep -qx "$BUMP" "$FAKE/gh/tags/v1.0.0" &&
    check "release created without the note" not_grep 'not live' "$FAKE/gh/releases/v1.0.0" &&
    check "release has the changelog" grep -q 'Parse empty input.' "$FAKE/gh/releases/v1.0.0"
}

test_sync_heal_without_history_fails_without_tagging() {
    write_changelog
    echo '["0.0.0","1.0.0"]' > "$FAKE/npm/view/my-lib"
    run sync
    check "exit 1" test $STATUS -eq 1 &&
    check "explains" grep -q 'could not find the commit that set my-lib to 1.0.0' <<< "$OUT" &&
    check "no tag" not_called "git/refs"
}

test_setup_removes_extra_deployment_policies() {
    logged_in
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    echo '{"alice":"read-write"}' > "$FAKE/npm/collaborators/my-lib"
    printf '1\tmain\tbranch\n2\tdev\tbranch\n3\tv*\ttag\n' > "$FAKE/gh/branch-policies"
    echo '{"id":"cfg1","type":"github","file":"release.yml","repository":"acme/my-lib","environment":"npm-publish","permissions":["createStagedPackage"]}' > "$FAKE/npm/trust/my-lib"
    run setup
    check "exit 0" test $STATUS -eq 0 &&
    check "dev removed" called "-X DELETE repos/$REPO/environments/npm-publish/deployment-branch-policies/2" &&
    check "tag policy removed" called "-X DELETE repos/$REPO/environments/npm-publish/deployment-branch-policies/3" &&
    check "main kept" not_called "deployment-branch-policies/1" &&
    check "no second main" not_called "-f name=main"
}

test_sync_skips_version_neither_live_nor_staged_now() {
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    run sync
    check "exit 0" test $STATUS -eq 0 &&
    check "no tag" not_called "git/refs" &&
    check "no release" not_called "gh release create"
}

test_sync_leaves_rejected_version_without_release() {
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    touch "$FAKE/gh/tags/v1.0.0"
    run sync
    check "exit 0" test $STATUS -eq 0 &&
    check "no release recreated" not_called "gh release create"
}

test_sync_without_changelog_uses_generic_body() {
    single_package "0.0.0"
    echo '["0.0.0-stage"]' > "$FAKE/npm/view/my-lib"
    export STAGED_PACKAGES='[{"name":"my-lib","version":"0.0.0"}]'
    run sync
    check "exit 0" test $STATUS -eq 0 &&
    check "generic body" grep -q 'This version has no CHANGELOG.md entry.' "$FAKE/gh/releases/v0.0.0"
}

test_sync_uses_workspace_tags() {
    make_workspace
    echo '["1.0.0"]' > "$FAKE/npm/view/@acme%2Fa"
    echo '["2.0.0"]' > "$FAKE/npm/view/c"
    echo '[]' > "$FAKE/npm/view/d"
    export STAGED_PACKAGES='[{"name":"@acme/a","version":"1.0.0"},{"name":"c","version":"2.0.0"}]'
    run sync
    check "exit 0" test $STATUS -eq 0 &&
    check "scoped tag" test -f "$FAKE/gh/tags/@acme%2Fa@1.0.0" &&
    check "plain tag" test -f "$FAKE/gh/tags/c@2.0.0"
}

test_sync_reports_pending_while_staged() {
    write_changelog
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    export STAGED_PACKAGES='[{"name":"my-lib","version":"1.0.0"}]'
    run sync
    check "exit 0" test $STATUS -eq 0 &&
    check "pending" grep -qx 'pending=true' "$GITHUB_OUTPUT"
}

test_sync_reports_pending_for_existing_staged_release() {
    write_changelog
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    touch "$FAKE/gh/tags/v1.0.0"
    staged_release_body > "$FAKE/gh/releases/v1.0.0"
    run sync
    check "exit 0" test $STATUS -eq 0 &&
    check "pending" grep -qx 'pending=true' "$GITHUB_OUTPUT"
}

test_sync_not_pending_once_live() {
    write_changelog
    echo '["0.0.0","1.0.0"]' > "$FAKE/npm/view/my-lib"
    touch "$FAKE/gh/tags/v1.0.0"
    staged_release_body > "$FAKE/gh/releases/v1.0.0"
    run sync
    check "exit 0" test $STATUS -eq 0 &&
    check "not pending" grep -qx 'pending=false' "$GITHUB_OUTPUT"
}

staged_release_body() {
    printf '%s\n' "> [!NOTE]" "> \`my-lib@1.0.0\` is staged on npm, not live until a maintainer approves it (\`pnpm stage approve\`)." \
        "<!-- release.sh: staged, not live -->" "" "### Major Changes" "" "- Parse empty input."
}

# --- followup --------------------------------------------------------------------

test_followup_starts_chain_after_staging() {
    echo 30 > "$FAKE/gh/followup-timer"
    export STAGED_PACKAGES='[{"name":"my-lib","version":"1.0.0"}]'
    run followup
    check "exit 0" test $STATUS -eq 0 &&
    check "dispatches check 1 on main" called "gh workflow run release-followup.yml --repo $REPO --ref main -f attempt=1"
}

test_followup_continues_chain() {
    echo 30 > "$FAKE/gh/followup-timer"
    FOLLOWUP_ATTEMPT=4 run followup
    check "exit 0" test $STATUS -eq 0 &&
    check "dispatches check 5" called "-f attempt=5"
}

test_followup_needs_staging_to_start() {
    echo 30 > "$FAKE/gh/followup-timer"
    run followup
    check "exit 0" test $STATUS -eq 0 &&
    check "no dispatch" not_called "gh workflow run"
}

test_followup_stops_at_the_limit() {
    echo 30 > "$FAKE/gh/followup-timer"
    FOLLOWUP_ATTEMPT=12 run followup
    check "exit 0" test $STATUS -eq 0 &&
    check "no dispatch" not_called "gh workflow run" &&
    check "tells what to do" grep -q 'gh workflow run release.yml' "$GITHUB_STEP_SUMMARY"
}

test_followup_without_wait_timer_never_loops() {
    export STAGED_PACKAGES='[{"name":"my-lib","version":"1.0.0"}]'
    run followup
    check "exit 0" test $STATUS -eq 0 &&
    check "no dispatch" not_called "gh workflow run" &&
    check "explains" grep -q 'has no wait timer' <<< "$OUT"
}

existing_stage_only_package() {
    logged_in
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    echo '{"alice":"read-write"}' > "$FAKE/npm/collaborators/my-lib"
    printf '1\tmain\tbranch\n' > "$FAKE/gh/branch-policies"
    echo '{"id":"cfg1","type":"github","file":"release.yml","repository":"acme/my-lib","environment":"npm-publish","permissions":["createStagedPackage"]}' > "$FAKE/npm/trust/my-lib"
}

test_setup_turns_on_immutable_releases() {
    existing_stage_only_package
    run setup
    check "exit 0" test $STATUS -eq 0 &&
    check "enabled" called "-X PUT repos/$REPO/immutable-releases" &&
    check "reported" grep -q 'Immutable releases: on' <<< "$OUT"
}

test_setup_keeps_immutable_releases_on() {
    existing_stage_only_package
    echo true > "$FAKE/gh/immutable"
    run setup
    check "exit 0" test $STATUS -eq 0 &&
    check "no PUT" not_called "-X PUT repos/$REPO/immutable-releases" &&
    check "reported" grep -q 'Immutable releases: already on' <<< "$OUT"
}

test_setup_continues_when_immutable_releases_refused() {
    existing_stage_only_package
    touch "$FAKE/gh/immutable-refused"
    run setup
    check "exit 0" test $STATUS -eq 0 &&
    check "warns with the manual step" grep -q 'Settings > General > Releases' <<< "$OUT" &&
    check "still configures the environment" called "environments/npm-publish"
}

test_setup_creates_followup_environment() {
    logged_in
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    echo '{"alice":"read-write"}' > "$FAKE/npm/collaborators/my-lib"
    printf '1\tmain\tbranch\n' > "$FAKE/gh/branch-policies"
    echo '{"id":"cfg1","type":"github","file":"release.yml","repository":"acme/my-lib","environment":"npm-publish","permissions":["createStagedPackage"]}' > "$FAKE/npm/trust/my-lib"
    run setup
    check "exit 0" test $STATUS -eq 0 &&
    check "follow-up environment configured" called "-X PUT repos/$REPO/environments/release-followup"
}

test_setup_check_reports_and_changes_nothing() {
    run setup --check
    check "exit 1 when something would change" test $STATUS -eq 1 &&
    check "immutable releases reported" grep -q '~ Immutable releases: off -> on' <<< "$OUT" &&
    check "environment reported" grep -q '~ GitHub environment npm-publish' <<< "$OUT" &&
    check "no write to GitHub" not_called "-X P" &&
    check "no npm call" not_called "npm "
}

test_setup_check_passes_when_github_is_configured() {
    echo true > "$FAKE/gh/immutable"
    printf '1\tmain\tbranch\n' > "$FAKE/gh/branch-policies"
    run setup --check
    check "exit 0" test $STATUS -eq 0 &&
    check "nothing pending" test "$(grep -c '~' <<< "$OUT")" -eq 0 &&
    check "no write to GitHub" not_called "-X P"
}

test_setup_check_does_not_count_the_followup_environment_on_a_private_repo() {
    echo true > "$FAKE/gh/immutable"
    echo true > "$FAKE/gh/private"
    run setup --check
    check "follow-up environment is a warning" grep -q '! No release-followup environment' <<< "$OUT" &&
    check "only the publish environment is pending" test "$(grep -c '~' <<< "$OUT")" -eq 1
}

test_setup_github_only_stops_before_npm() {
    run setup --github-only
    check "exit 0" test $STATUS -eq 0 &&
    check "immutable releases on" called "-X PUT repos/$REPO/immutable-releases" &&
    check "environment configured" called "-X PUT repos/$REPO/environments/npm-publish" &&
    check "no npm call" not_called "npm "
}

# --- preflight -----------------------------------------------------------------

test_preflight_passes() {
    export GITHUB_WORKFLOW_REF="$REPO/.github/workflows/release.yml@refs/heads/main"
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    run preflight
    check "exit 0" test $STATUS -eq 0
}

test_preflight_fails_on_repository_url_mismatch() {
    export GITHUB_WORKFLOW_REF="$REPO/.github/workflows/release.yml@refs/heads/main"
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    jq '.repository.url = "git+https://github.com/someone/else.git"' package.json > p && mv p package.json
    run preflight
    check "exit 1" test $STATUS -eq 1 &&
    check "names the field" grep -q "repository.url is 'git+https://github.com/someone/else.git'" <<< "$OUT" &&
    check "says run ./init.sh" grep -q 'Run ./init.sh' <<< "$OUT"
}

test_preflight_fails_on_wrong_workflow_ref() {
    export GITHUB_WORKFLOW_REF="$REPO/.github/workflows/release.yml@refs/heads/feature"
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    run preflight
    check "exit 1" test $STATUS -eq 1 &&
    check "names the trusted ref" grep -q "npm trusts only $REPO/.github/workflows/release.yml@refs/heads/main" <<< "$OUT"
}

test_preflight_fails_when_package_missing() {
    export GITHUB_WORKFLOW_REF="$REPO/.github/workflows/release.yml@refs/heads/main"
    run preflight
    check "exit 1" test $STATUS -eq 1 &&
    check "says not on npm" grep -q 'my-lib is not on npm' <<< "$OUT"
}

# --- setup ---------------------------------------------------------------------

logged_in() { echo alice > "$FAKE/npm-whoami"; }

test_setup_treats_only_e404_as_absent() {
    logged_in
    printf '%s\n' "npm error code ETIMEDOUT" "npm error network request failed" > "$FAKE/npm/view/my-lib.err"
    run setup --yes
    check "exit 1" test $STATUS -eq 1 &&
    check "explains" grep -q 'Could not check my-lib on npm (not a 404)' <<< "$OUT" &&
    check "no stub staged" not_called "npm stage publish" &&
    check "no trust created" not_called "npm trust github"
}

test_setup_bootstraps_absent_package_on_e404() {
    logged_in
    run setup --yes
    check "exit 0" test $STATUS -eq 0 &&
    check "stub staged under a dist-tag" called "npm stage publish --tag bootstrap --access public" &&
    check "stub is the bootstrap version" grep -q '"0.0.0-bootstrap.0"' "$FAKE/staged-package.json" &&
    check "stub kept: rejecting it would unpublish the package" not_called "npm stage reject" &&
    check "stage-only trust" called "npm trust github my-lib --repo $REPO --file release.yml --env npm-publish --allow-stage-publish --yes" &&
    check "never allow-publish" not_called "--allow-publish " &&
    check "2FA required" called "npm access set mfa=publish my-lib" &&
    check "environment limited to main" called "deployment-branch-policies -f name=main -f type=branch"
}

# A package whose only version is npm's placeholder, with our stub staged.
placeholder_package() {
    logged_in
    echo '{"alice":"read-write"}' > "$FAKE/npm/collaborators/my-lib"
    printf '1\tmain\tbranch\n' > "$FAKE/gh/branch-policies"
    echo '{"id":"cfg1","type":"github","file":"release.yml","repository":"acme/my-lib","environment":"npm-publish","permissions":["createStagedPackage"]}' > "$FAKE/npm/trust/my-lib"
    echo '["0.0.0-stage"]' > "$FAKE/npm/view/my-lib"
    echo '[{"id":"stub-0","packageName":"my-lib","version":"0.0.0-bootstrap.0"},{"id":"real-1","packageName":"my-lib","version":"1.0.0"}]' > "$FAKE/npm/stage-list"
}

# npm asks for 2FA in the browser only when it can talk to the terminal.
test_setup_lets_npm_2fa_prompts_through() {
    placeholder_package
    echo '["0.0.0-stage","1.0.0"]' > "$FAKE/npm/view/my-lib"
    run setup --yes
    check "exit 0" test $STATUS -eq 0 &&
    check "stage reject prompt shown" grep -q 'fake npm: 2FA prompt for stage reject' <<< "$OUT" &&
    check "access set prompt shown" grep -q 'fake npm: 2FA prompt for access set' <<< "$OUT"
}

test_setup_keeps_stub_until_a_real_version_is_live() {
    placeholder_package
    run setup --yes
    check "exit 0" test $STATUS -eq 0 &&
    check "stub not rejected" not_called "npm stage reject" &&
    check "explains" grep -q 'placeholder stays staged until the first release is live' <<< "$OUT"
}

test_setup_removes_stub_once_a_real_version_is_live() {
    placeholder_package
    echo '["0.0.0-stage","1.0.0"]' > "$FAKE/npm/view/my-lib"
    run setup --yes
    check "exit 0" test $STATUS -eq 0 &&
    check "stub rejected" called "npm stage reject stub-0" &&
    check "real version untouched" not_called "stage reject real-1"
}

test_setup_uses_next_bootstrap_number() {
    logged_in
    echo '[{"id":"old","packageName":"my-lib","version":"0.0.0-bootstrap.0"},{"id":"older","packageName":"my-lib","version":"0.0.0-bootstrap.2"}]' > "$FAKE/npm/stage-list"
    run setup --yes
    check "exit 0" test $STATUS -eq 0 &&
    check "stub is bootstrap.3" grep -q '"0.0.0-bootstrap.3"' "$FAKE/staged-package.json"
}

test_setup_reports_npm_unpublish_block() {
    logged_in
    jq -n '{time: {created: (now - 3600 | todate), "0.0.0-stage": (now - 3600 | todate),
            unpublished: {time: (now - 3600 | todate), versions: ["0.0.0-stage"]}}}' > "$FAKE/registry/my-lib"
    run setup --yes
    check "exit 1" test $STATUS -eq 1 &&
    check "says until when" grep -q "refuses the name until 20" <<< "$OUT" &&
    check "no stub staged" not_called "npm stage publish"
}

test_setup_recreates_package_after_the_block() {
    logged_in
    jq -n '{time: {created: (now - 90000 | todate), "0.0.0-stage": (now - 90000 | todate),
            unpublished: {time: (now - 90000 | todate), versions: ["0.0.0-stage"]}}}' > "$FAKE/registry/my-lib"
    run setup --yes
    check "exit 0" test $STATUS -eq 0 &&
    check "stub staged" called "npm stage publish"
}

# The registry document of marked-github-markdown-alerts after its
# placeholder was rejected, moved 2 days back so npm's 24 hours are over.
# The rejected 0.0.0-bootstrap.0 appears nowhere in it.
unpublished_doc() {
    jq -n '(now - 172800) as $t | ($t | todate) as $d | {time: {created: $d, modified: $d,
        "0.0.0-stage": $d, unpublished: {time: $d, versions: ["0.0.0-stage"]}}}'
}

test_setup_skips_placeholder_number_of_a_deleted_package() {
    logged_in
    unpublished_doc > "$FAKE/registry/my-lib"
    run setup --yes
    check "exit 0" test $STATUS -eq 0 &&
    check "stub is bootstrap.1" grep -q '"0.0.0-bootstrap.1"' "$FAKE/staged-package.json"
}

test_setup_tries_next_placeholder_number_when_refused() {
    logged_in
    unpublished_doc > "$FAKE/registry/my-lib"
    echo 0.0.0-bootstrap.1 > "$FAKE/npm/stage-refused"
    run setup --yes
    check "exit 0" test $STATUS -eq 0 &&
    check "says it retries" grep -q 'npm refused 0.0.0-bootstrap.1. Trying 0.0.0-bootstrap.2.' <<< "$OUT" &&
    check "stub is bootstrap.2" grep -q '"0.0.0-bootstrap.2"' "$FAKE/staged-package.json"
}

test_setup_gives_up_after_three_placeholder_numbers() {
    logged_in
    printf '%s\n' 0.0.0-bootstrap.0 0.0.0-bootstrap.1 0.0.0-bootstrap.2 > "$FAKE/npm/stage-refused"
    run setup --yes
    check "exit 1" test $STATUS -eq 1 &&
    check "explains" grep -q 'tried 3 placeholder versions' <<< "$OUT" &&
    check "no trust" not_called "npm trust github"
}

test_approve_approves_only_the_current_version() {
    placeholder_package
    run approve --yes
    check "exit 0" test $STATUS -eq 0 &&
    check "approves 1.0.0" called "npm stage approve real-1" &&
    check "never approves the stub" not_called "stage approve stub-0" &&
    check "2FA prompt shown" grep -q 'fake npm: 2FA prompt for stage approve' <<< "$OUT"
}

test_approve_removes_stub_after_release_is_live() {
    placeholder_package
    echo '["0.0.0-stage","1.0.0"]' > "$FAKE/npm/view/my-lib"
    run approve --yes
    check "exit 0" test $STATUS -eq 0 &&
    check "stub rejected" called "npm stage reject stub-0"
}

otp_given_to() { grep -qF -- "123456 $1" "$FAKE/otp" 2> /dev/null; }

test_approve_passes_otp_through_the_environment() {
    placeholder_package
    run approve --yes --otp 123456
    check "exit 0" test $STATUS -eq 0 &&
    check "stage approve got it" otp_given_to "stage approve real-1" &&
    check "not on any command line" not_called "123456" &&
    check "not printed" test "$(grep -c 123456 <<< "$OUT")" -eq 0
}

test_approve_accepts_otp_with_equals_sign() {
    placeholder_package
    run approve --yes --otp=123456
    check "exit 0" test $STATUS -eq 0 &&
    check "stage approve got it" otp_given_to "stage approve real-1"
}

test_otp_from_the_environment_goes_only_to_2fa_commands() {
    placeholder_package
    echo '["0.0.0-stage","1.0.0"]' > "$FAKE/npm/view/my-lib"
    export NPM_CONFIG_OTP=123456
    run approve --yes
    unset NPM_CONFIG_OTP
    check "exit 0" test $STATUS -eq 0 &&
    check "stage reject got it" otp_given_to "stage reject stub-0" &&
    check "whoami did not" test "$(grep -c 'whoami' "$FAKE/otp")" -eq 0 &&
    check "stage list did not" test "$(grep -c 'stage list' "$FAKE/otp")" -eq 0 &&
    check "view did not" test "$(grep -c ' view ' "$FAKE/otp")" -eq 0
}

test_setup_passes_otp_to_trust_and_access() {
    logged_in
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    echo '{"alice":"read-write"}' > "$FAKE/npm/collaborators/my-lib"
    printf '1\tmain\tbranch\n' > "$FAKE/gh/branch-policies"
    run setup --yes --otp 123456
    check "exit 0" test $STATUS -eq 0 &&
    check "trust github got it" otp_given_to "trust github my-lib" &&
    check "access set got it" otp_given_to "access set mfa=publish my-lib" &&
    check "not on any command line" not_called "123456"
}

test_without_otp_npm_gets_none() {
    placeholder_package
    run approve --yes
    check "exit 0" test $STATUS -eq 0 &&
    check "no call carried one" test ! -e "$FAKE/otp"
}

test_otp_that_is_not_a_code_is_refused_and_not_echoed() {
    placeholder_package
    run approve --yes --otp hunter2
    check "exit 2" test $STATUS -eq 2 &&
    check "explains" grep -q -- '--otp takes the digits' <<< "$OUT" &&
    check "value not echoed" test "$(grep -c hunter2 <<< "$OUT")" -eq 0 &&
    check "npm never ran" not_called "npm "
}

test_approve_refuses_unknown_options() {
    placeholder_package
    run approve --otpp 123456
    check "exit 2" test $STATUS -eq 2 &&
    check "npm never ran" not_called "npm "
}

test_registry_fails_on_unpublished_package() {
    jq -n '{time: {unpublished: {time: (now - 3600 | todate), versions: ["0.0.0-stage"]}}}' > "$FAKE/registry/my-lib"
    run registry
    check "exit 1" test $STATUS -eq 1 &&
    check "names the block" grep -q 'refuses the name until' <<< "$OUT"
}

test_registry_passes_for_live_package() {
    echo '{"versions":{"1.0.0":{}},"time":{"1.0.0":"2026-01-01T00:00:00.000Z"}}' > "$FAKE/registry/my-lib"
    run registry
    check "exit 0" test $STATUS -eq 0
}

test_setup_prompt_without_tty_fails_loudly() {
    logged_in
    run setup
    check "exit 1" test $STATUS -eq 1 &&
    check "explains" grep -q 'stdin is not a terminal' <<< "$OUT" &&
    check "no stub staged" not_called "npm stage publish"
}

test_setup_refuses_trust_config_with_create_package() {
    logged_in
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    echo '{"alice":"read-write"}' > "$FAKE/npm/collaborators/my-lib"
    echo '{"id":"cfg1","type":"github","file":"release.yml","repository":"acme/my-lib","environment":"npm-publish","permissions":["createPackage","createStagedPackage"]}' > "$FAKE/npm/trust/my-lib"
    run setup --yes
    check "exit 1" test $STATUS -eq 1 &&
    check "explains" grep -q "also allows direct 'npm publish'" <<< "$OUT" &&
    check "prints the revoke command" grep -q 'npm trust revoke my-lib --id cfg1' <<< "$OUT" &&
    check "no new trust" not_called "npm trust github"
}

test_setup_keeps_matching_stage_only_config() {
    logged_in
    echo '["0.0.0"]' > "$FAKE/npm/view/my-lib"
    echo '{"alice":"read-write"}' > "$FAKE/npm/collaborators/my-lib"
    printf '1\tmain\tbranch\n' > "$FAKE/gh/branch-policies"
    echo '{"id":"cfg1","type":"github","file":"release.yml","repository":"Acme/My-Lib","environment":"npm-publish","permissions":["createStagedPackage"]}' > "$FAKE/npm/trust/my-lib"
    run setup
    check "exit 0" test $STATUS -eq 0 &&
    check "no new trust" not_called "npm trust github" &&
    check "no stub" not_called "npm stage publish" &&
    check "no second branch policy" not_called "-f name=main"
}

test_setup_refuses_foreign_package() {
    logged_in
    echo '["3.0.0"]' > "$FAKE/npm/view/my-lib"
    echo '{"mallory":"read-write"}' > "$FAKE/npm/collaborators/my-lib"
    run setup --yes
    check "exit 1" test $STATUS -eq 1 &&
    check "explains" grep -q 'belongs to someone else' <<< "$OUT"
}

test_setup_rejects_wrong_repository_url() {
    logged_in
    jq 'del(.repository)' package.json > p && mv p package.json
    run setup --yes
    check "exit 1" test $STATUS -eq 1 &&
    check "says run ./init.sh" grep -q 'Run ./init.sh first' <<< "$OUT"
}

# --- package enumeration ---------------------------------------------------------

make_workspace() {
    jq -n '{name: "root", private: true, version: "0.0.0"}' > package.json
    cat > pnpm-workspace.yaml <<'EOF'
# comment
packages:
  - 'packages/*'
  - "tools/**"   # nested
  - '!packages/skip'
onlyBuiltDependencies:
  - esbuild
EOF
    local r="git+https://github.com/$REPO.git"
    mkdir -p packages/a packages/b packages/skip packages/no-manifest tools/x/c tools/x/node_modules/dep apps/d
    jq -n --arg r "$r" '{name: "@acme/a", version: "1.0.0", repository: {url: $r}}' > packages/a/package.json
    jq -n '{name: "b", version: "1.0.0", private: true}' > packages/b/package.json
    jq -n '{name: "skip", version: "1.0.0"}' > packages/skip/package.json
    jq -n --arg r "$r" '{name: "c", version: "2.0.0", repository: {url: $r}}' > tools/x/c/package.json
    jq -n '{name: "dep", version: "9.9.9"}' > tools/x/node_modules/dep/package.json
    jq -n '{name: "d", version: "1.0.0"}' > apps/d/package.json
}

test_packages_single_package() {
    run packages
    check "root package" test "$OUT" == $'.\tmy-lib\t1.0.0' &&
    check "no pnpm" not_called "pnpm"
}

test_packages_single_private_package() {
    jq '.private = true' package.json > p && mv p package.json
    run packages
    check "nothing" test -z "$OUT"
}

test_packages_workspace_before_install() {
    make_workspace
    run packages
    check "workspace packages" test "$OUT" == $'packages/a\t@acme/a\t1.0.0\ntools/x/c\tc\t2.0.0' &&
    check "no pnpm" not_called "pnpm" &&
    check "no node_modules exists" test ! -d node_modules
}

test_workflow_derivation() {
    run workflow
    check "file and environment" test "$OUT" == $'release.yml\tnpm-publish'
}

test_workflow_derivation_rejects_two_token_workflows() {
    cp .github/workflows/release.yml .github/workflows/other.yml
    run workflow
    check "exit 1" test $STATUS -eq 1 &&
    check "explains" grep -q "Expected exactly one workflow with 'id-token: write'" <<< "$OUT"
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
