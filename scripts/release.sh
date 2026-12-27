#!/usr/bin/env bash
# Release helper for changesets with staged npm trusted publishing (OIDC).
#
# SHARED FILE: keep it byte-identical in
#   neg4n/good-typescript-library-template    (one package: the repo root)
#   neg4n/good-typescript-libraries-template  (pnpm workspace: packages/*)
# The only branch on repo shape is "does pnpm-workspace.yaml exist".
#
# Usage: scripts/release.sh <command>
#
#   setup [--yes]  Maintainer, local, logged in to npm. Immutable GitHub
#                  releases, then for every public
#                  package: GitHub environment limited to main, npm package
#                  (bootstrap stub if absent), stage-only trusted publisher,
#                  2FA required for publishing. Idempotent. init.sh runs it.
#                  --github-only stops before npm and needs no npm login.
#                  --otp <code> answers npm's 2FA with a one-time password
#                  (also read from NPM_CONFIG_OTP). approve takes it too.
#                  --check reports what the GitHub side would change and
#                  changes nothing.
#   preflight      CI pack job, no credentials. Fails with the fix when npm
#                  would reject the OIDC exchange.
#   guard          CI select job. Turns mode "publish" into "none" when every
#                  planned version already has its git tag (it was staged once).
#   sync           CI github job. Creates missing tags and GitHub releases for
#                  versions that were staged in this run or are live on npm.
#                  Writes pending=true to GITHUB_OUTPUT while a release still
#                  says "staged, not live".
#   approve        Maintainer, local. Approves the staged current version of
#                  every package with 2FA (never a placeholder), then removes
#                  the placeholder once a real version is live.
#   registry       CI select job, no credentials. Fails with the fix when npm
#                  unpublished a package, before changesets fails on it.
#   followup       CI, after sync reported pending. Starts release-followup.yml,
#                  which waits FOLLOWUP_WAIT minutes on its environment's wait
#                  timer (no runner, no billed minutes), runs sync and calls
#                  this again. Stops when nothing is pending or after
#                  FOLLOWUP_MAX runs.
#   packages       Prints "<dir> <name> <version>" (tab-separated) per public package.
#   workflow       Prints "<workflow file> <environment>" (tab-separated) that
#                  npm trusts.
#
# Needs bash 3.2+, jq, gh and npm (setup: npm >= 11.15.0, else it runs
# npm@NPM_PINNED through npx).

set -uo pipefail

readonly REGISTRY="https://registry.npmjs.org/"
readonly NPM_MIN="11.15.0"          # first npm with `npm trust` and `npm stage`
readonly NPM_PINNED="npm@11.21.3"
readonly BOOTSTRAP_PREFIX="0.0.0-bootstrap."  # placeholder versions: 0.0.0-bootstrap.N
readonly UNPUBLISH_BLOCK=86400                # npm blocks an unpublished name for 24 hours
readonly STAGE_PERMISSION="createStagedPackage"
readonly PUBLISH_PERMISSION="createPackage"
readonly FOLLOWUP_WORKFLOW="release-followup.yml" # must match the file name
readonly FOLLOWUP_ENV="release-followup"          # must match its `environment:`
readonly FOLLOWUP_WAIT=30                         # minutes between checks
readonly FOLLOWUP_MAX=12                          # checks per staged release (6 hours)
readonly STAGED_MARKER="<!-- release.sh: staged, not live -->"

NPM=(npm)
NPM_USER=""
# A one-time password for npm's 2FA commands, from --otp or NPM_CONFIG_OTP.
# It reaches npm in the environment of those commands only. It is never put
# on a command line, where `ps` shows it to every user of the machine, and
# never sent with a call that needs no 2FA.
OTP="${NPM_CONFIG_OTP:-${npm_config_otp:-}}"
unset NPM_CONFIG_OTP npm_config_otp
ASSUME_YES=false
# setup --check reports what the GitHub side of setup would change, and
# changes nothing.
CHECK=false
PENDING=0
WORKFLOW_FILE=""
WORKFLOW_ENV=""

# --- output ---------------------------------------------------------------------

is_ci() { [[ "${GITHUB_ACTIONS:-}" == "true" ]]; }

ok()   { echo " ✓ $*"; }
note() { echo "   $*"; }
pending() { echo " ~ $*"; PENDING=$((PENDING + 1)); }
warn() { if is_ci; then echo "::warning::$*"; else echo " ! $*"; fi; }
fail() { if is_ci; then echo "::error::$*"; else echo " ✗ $*" >&2; fi; }

summary() {
    if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
        printf '%s\n' "$@" >> "$GITHUB_STEP_SUMMARY"
    else
        printf '%s\n' "$@"
    fi
}

# ask "Question?" -> 0 for yes, 1 for no, 2 when nobody can answer.
ask() {
    local reply
    if $ASSUME_YES; then return 0; fi
    if [[ ! -t 0 ]]; then
        fail "'$1' needs an answer, but stdin is not a terminal. Re-run in a terminal, or pass --yes."
        return 2
    fi
    read -r -p "   $1 [Y/n] " reply
    [[ -z "$reply" || "$reply" =~ ^[Yy] ]]
}

# --- repository shape -------------------------------------------------------------

is_workspace() { [[ -f pnpm-workspace.yaml ]]; }

# The `packages:` globs of pnpm-workspace.yaml, one per line, quotes removed.
# Block style only (`- 'packages/*'`), which is what pnpm writes.
workspace_patterns() {
    awk -v q="'" '
        /^packages:[[:space:]]*$/ { inside = 1; next }
        inside && /^[^[:space:]#]/ { inside = 0 }
        inside && /^[[:space:]]*-[[:space:]]*/ {
            line = $0
            sub(/^[[:space:]]*-[[:space:]]*/, "", line)
            sub(/[[:space:]]+#.*$/, "", line)
            sub(/[[:space:]]+$/, "", line)
            gsub("^[\"" q "]|[\"" q "]$", "", line)
            if (line != "") print line
        }' pnpm-workspace.yaml
}

# Workspace package directories, relative to the repo root. Reads files only,
# so it works before `pnpm install`. Like pnpm, `*` stays inside one path
# segment, `**` spans segments, and `!pattern` excludes.
workspace_dirs() {
    local pattern dir base exclude skip
    local includes=() excludes=()
    while IFS= read -r pattern; do
        pattern="${pattern#./}"
        pattern="${pattern%/}"
        case "$pattern" in
            '!'*) excludes+=("${pattern#!}") ;;
            *) includes+=("$pattern") ;;
        esac
    done < <(workspace_patterns)

    for pattern in "${includes[@]+"${includes[@]}"}"; do
        if [[ "$pattern" == *'**'* ]]; then
            base="${pattern%%\**}"
            base="${base%/}"
            [[ -d "${base:-.}" ]] || continue
            while IFS= read -r dir; do
                dir="${dir#./}"
                # shellcheck disable=SC2053 # the pattern is a glob on purpose
                [[ "$dir" == ${pattern//\*\*/*} ]] && echo "$dir"
            done < <(find "${base:-.}" -name package.json -not -path '*/node_modules/*' -exec dirname {} \;)
        else
            shopt -s nullglob
            # shellcheck disable=SC2206 # glob expansion is the point
            local matches=($pattern)
            shopt -u nullglob
            for dir in "${matches[@]+"${matches[@]}"}"; do
                [[ -f "$dir/package.json" ]] && echo "${dir%/}"
            done
        fi
    done | sort -u | while IFS= read -r dir; do
        skip=false
        for exclude in "${excludes[@]+"${excludes[@]}"}"; do
            # shellcheck disable=SC2053
            [[ "$dir" == ${exclude//\*\*/*} ]] && skip=true
        done
        $skip || echo "$dir"
    done
}

# "<dir>\t<name>\t<version>" for every package that changesets publishes: the
# root of a single-package repo, or the non-private workspace packages (the
# workspace root is never published by changesets).
packages() {
    local dir
    if is_workspace; then
        while IFS= read -r dir; do
            jq -r --arg d "$dir" 'select(.private != true) | [$d, .name, .version] | @tsv' "$dir/package.json"
        done < <(workspace_dirs)
    else
        jq -r 'select(.private != true) | [".", .name, .version] | @tsv' package.json
    fi
}

# Same rule as @changesets/cli buildGitTag: v1.2.3 in a single-package repo,
# name@1.2.3 in a workspace.
tag_for() { if is_workspace; then echo "$1@$2"; else echo "v$2"; fi; }

# The workflow npm trusts is the only one with `id-token: write`, and the
# environment is that file's `environment:`. Deriving both keeps the workflow
# file the single source of truth for the trusted-publisher config.
detect_workflow() {
    local files=() file
    shopt -s nullglob
    for file in .github/workflows/*.yml .github/workflows/*.yaml; do
        grep -qE '^[[:space:]]*id-token:[[:space:]]*write' "$file" && files+=("$file")
    done
    shopt -u nullglob
    if [[ ${#files[@]} -ne 1 ]]; then
        fail "Expected exactly one workflow with 'id-token: write', found: ${files[*]:-none}"
        return 1
    fi
    WORKFLOW_FILE=$(basename "${files[0]}")
    WORKFLOW_ENV=$(sed -n -E 's/^[[:space:]]*environment:[[:space:]]*([A-Za-z0-9_.-]+)[[:space:]]*$/\1/p' "${files[0]}" | head -1)
    if [[ -z "$WORKFLOW_ENV" ]]; then
        fail "${WORKFLOW_FILE} has no 'environment:' line for its publish job"
        return 1
    fi
}

# Accepts the forms npm and init.sh write: git+https://github.com/o/r.git,
# https://github.com/o/r(.git). Prints https://github.com/o/r.
normalize_repo_url() {
    local url="$1"
    url="${url#git+}"
    url="${url%.git}"
    url="${url%/}"
    echo "$url"
}

repository_url() { jq -r '.repository.url // .repository // ""' "$1/package.json"; }

# --- registry and GitHub reads ------------------------------------------------------

# Prints the JSON array of published (live) versions. Staged versions are not
# in it. Exit 0 found, 3 the package does not exist (E404), 1 any other error.
npm_versions() {
    local name="$1" out rc
    out=$("${NPM[@]}" view "$name" versions --json --registry="$REGISTRY" 2>&1)
    rc=$?
    if [[ $rc -eq 0 ]]; then
        jq -c 'if type == "array" then . else [.] end' <<< "$out" 2> /dev/null && return 0
        echo "unexpected npm output: $out" >&2
        return 1
    fi
    if grep -q 'E404' <<< "$out"; then return 3; fi
    echo "$out" >&2
    return 1
}

# The public registry document, read without npm: for an unpublished package
# it still has time.unpublished, where `npm view` only answers E404.
registry_doc() {
    curl -sS --max-time 20 "${REGISTRY}${1/\//%2f}" 2> /dev/null
}

# Prints the UTC time until which npm refuses the name, when npm unpublished
# the whole package less than 24 hours ago. Prints nothing otherwise.
unpublish_block_until() {
    registry_doc "$1" | jq -r --argjson block "$UNPUBLISH_BLOCK" '
        (.time.unpublished.time // empty) | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601 + $block
        | select(. > now) | todate' 2> /dev/null
}

# true when npm unpublished the whole package (it may be past the 24 hours).
is_unpublished() {
    registry_doc "$1" | jq -e '.time.unpublished.time != null and ((.versions // {}) | length) == 0' > /dev/null 2>&1
}

# Real versions: live versions other than npm's 0.0.0-stage stand-in and our
# placeholders.
real_versions() {
    jq -c --arg b "$BOOTSTRAP_PREFIX" '[.[] | select(. != "0.0.0-stage" and (startswith($b) | not))]' <<< "$1"
}

is_live() { jq -e --arg v "$2" 'index($v) != null' <<< "$1" > /dev/null; }

# Exit 0 the tag exists on GitHub, 1 it does not, 2 the check failed.
tag_exists() {
    local out
    if out=$(gh api "repos/${GITHUB_REPOSITORY}/git/ref/tags/$1" 2>&1); then return 0; fi
    if grep -qE 'HTTP 404|Not Found' <<< "$out"; then return 1; fi
    echo "$out" >&2
    return 2
}

# Prints the newest commit whose <dir>/package.json has version $2 while its
# parent's does not: the Version Packages merge that the version was staged
# from. Needs full history (fetch-depth: 0).
release_commit() {
    local file="$1/package.json" version="$2" c v pv
    while IFS= read -r c; do
        v=$(git show "${c}:${file}" 2> /dev/null | jq -r '.version // empty' 2> /dev/null)
        [[ "$v" == "$version" ]] || continue
        pv=$(git show "${c}^:${file}" 2> /dev/null | jq -r '.version // empty' 2> /dev/null)
        [[ "$pv" == "$version" ]] && continue
        echo "$c"; return 0
    done < <(git log --format=%H -- "$file" 2> /dev/null)
    return 1
}

# Body of the "## <version>" section of a changesets CHANGELOG.md, empty if none.
changelog_section() {
    [[ -f "$1" ]] || return 0
    awk -v v="## $2" '$0 == v { f = 1; next } f && /^## / { exit } f { print }' "$1" \
        | sed -e '/./,$!d'
}

staged_note() {
    printf '%s\n' \
        "> [!NOTE]" \
        "> \`$1@$2\` is staged on npm, not live until a maintainer approves it (\`pnpm stage approve\`)." \
        "$STAGED_MARKER" \
        ""
}

# Drops everything up to and including the staged marker line.
strip_staged_note() {
    awk -v m="$STAGED_MARKER" 'found { print; next } $0 == m { found = 1 }' | sed -e '/./,$!d'
}

# ==============================================================================
# guard (CI select job). Input MODE, output mode=<mode> to GITHUB_OUTPUT.
# ==============================================================================
cmd_guard() {
    local mode="${MODE:-}" dir name version versions rc tag
    local planned=0 tagged=() failures=0
    if [[ "$mode" != "publish" ]]; then
        echo "mode=${mode}" >> "${GITHUB_OUTPUT:-/dev/stdout}"
        return 0
    fi

    while IFS=$'\t' read -r -u 3 dir name version; do
        versions=$(npm_versions "$name")
        rc=$?
        if [[ $rc -eq 3 ]]; then versions='[]'; elif [[ $rc -ne 0 ]]; then
            fail "Could not read ${name} from npm"; failures=$((failures + 1)); continue
        fi
        is_live "$versions" "$version" && continue
        planned=$((planned + 1))
        tag=$(tag_for "$name" "$version")
        tag_exists "$tag"
        rc=$?
        if [[ $rc -eq 0 ]]; then tagged+=("${name}@${version}"); elif [[ $rc -eq 2 ]]; then
            fail "Could not check tag ${tag}"; failures=$((failures + 1))
        fi
    done 3< <(packages)
    [[ $failures -eq 0 ]] || return 1

    if [[ $planned -gt 0 && ${#tagged[@]} -eq $planned ]]; then
        echo "mode=none" >> "${GITHUB_OUTPUT:-/dev/stdout}"
        summary "## Nothing to stage" ""
        for name in "${tagged[@]}"; do
            summary "- \`${name}\` was already staged (tag exists): approve or reject it with \`pnpm stage\`. A new release needs a new changeset."
        done
        return 0
    fi
    if [[ ${#tagged[@]} -gt 0 ]]; then
        warn "Already staged once (tag exists) but staged again in this run: ${tagged[*]}"
    fi
    echo "mode=publish" >> "${GITHUB_OUTPUT:-/dev/stdout}"
}

# ==============================================================================
# preflight (CI pack job). Collects every problem, then fails once.
# ==============================================================================
cmd_preflight() {
    local errors=() dir name version url expected expected_ref rc e
    detect_workflow || return 1
    expected="https://github.com/${GITHUB_REPOSITORY}"
    expected_ref="${GITHUB_REPOSITORY}/.github/workflows/${WORKFLOW_FILE}@refs/heads/main"

    if [[ "${GITHUB_WORKFLOW_REF:-}" != "$expected_ref" ]]; then
        errors+=("This run is ${GITHUB_WORKFLOW_REF:-unknown}, but npm trusts only ${expected_ref}. Release from main, or re-run ./init.sh after renaming the workflow.")
    fi

    while IFS=$'\t' read -r -u 3 dir name version; do
        url=$(repository_url "$dir")
        if [[ "$(normalize_repo_url "$url")" != "$expected" ]]; then
            errors+=("${name}: repository.url is '${url}', expected git+${expected}.git. npm provenance and trusted publishing need an exact match. Run ./init.sh.")
        fi
        npm_versions "$name" > /dev/null
        rc=$?
        if [[ $rc -eq 3 ]]; then
            errors+=("${name} is not on npm, so it has no trusted publisher. Run ./init.sh (or scripts/release.sh setup) locally, then re-run this workflow.")
        elif [[ $rc -ne 0 ]]; then
            errors+=("${name}: could not read the package from npm.")
        fi
    done 3< <(packages)

    if [[ ${#errors[@]} -gt 0 ]]; then
        for e in "${errors[@]}"; do fail "$e"; done
        summary "## Release preflight failed" ""
        for e in "${errors[@]}"; do summary "- $e"; done
        return 1
    fi
    ok "Preflight passed: ${GITHUB_REPOSITORY}, ${WORKFLOW_FILE}, environment ${WORKFLOW_ENV}"
}

# ==============================================================================
# sync (CI github job). Idempotent; derives everything from npm and GitHub state.
# Inputs: STAGED_PACKAGES (publish job output, JSON [{name, version}]), GITHUB_SHA.
# ==============================================================================
cmd_sync() {
    local staged="${STAGED_PACKAGES:-}" dir name version tag versions rc live staged_now
    local body notes file sha failures=0 pending=false
    [[ -n "$staged" ]] || staged='[]'
    file=$(mktemp)

    while IFS=$'\t' read -r -u 3 dir name version; do
        tag=$(tag_for "$name" "$version")
        versions=$(npm_versions "$name")
        rc=$?
        if [[ $rc -eq 3 ]]; then versions='[]'; elif [[ $rc -ne 0 ]]; then
            fail "Could not read ${name} from npm"; failures=$((failures + 1)); continue
        fi
        live=false
        is_live "$versions" "$version" && live=true
        staged_now=false
        jq -e --arg n "$name" --arg v "$version" 'any(.[]; .name == $n and .version == $v)' \
            <<< "$staged" > /dev/null 2>&1 && staged_now=true

        tag_exists "$tag"
        rc=$?
        if [[ $rc -eq 2 ]]; then fail "Could not check tag ${tag}"; failures=$((failures + 1)); continue; fi
        if [[ $rc -eq 1 ]]; then
            if ! $live && ! $staged_now; then
                note "${tag}: not staged in this run and not live on npm, no tag"
                continue
            fi
            # Staged in this run: the tarball was packed from GITHUB_SHA.
            # Healing a live version from a later run: tag the commit that set
            # this version, not the later run's commit.
            sha="$GITHUB_SHA"
            if ! $staged_now && ! sha=$(release_commit "$dir" "$version"); then
                fail "${tag}: could not find the commit that set ${name} to ${version}. Create the tag by hand."
                failures=$((failures + 1)); continue
            fi
            if gh api -X POST "repos/${GITHUB_REPOSITORY}/git/refs" \
                    -f ref="refs/tags/${tag}" -f sha="${sha}" > /dev/null; then
                ok "Created tag ${tag}"
            else
                fail "Could not create tag ${tag}"; failures=$((failures + 1)); continue
            fi
        fi

        if body=$(gh release view "$tag" --repo "$GITHUB_REPOSITORY" --json body --jq .body 2>&1); then
            if $live && grep -qxF "$STAGED_MARKER" <<< "$body"; then
                strip_staged_note <<< "$body" > "$file"
                if gh release edit "$tag" --repo "$GITHUB_REPOSITORY" --notes-file "$file" > /dev/null; then
                    ok "${tag} is live: removed the staged note from its release"
                else
                    fail "Could not edit release ${tag}"; failures=$((failures + 1))
                fi
            else
                ! $live && grep -qxF "$STAGED_MARKER" <<< "$body" && pending=true
                note "Release ${tag} is up to date"
            fi
            continue
        fi
        if ! grep -q 'release not found' <<< "$body"; then
            fail "Could not read release ${tag}: ${body}"; failures=$((failures + 1)); continue
        fi
        # A tag with no release that is neither live nor staged in this run is
        # most likely a rejected version: its tag stays as the receipt, and
        # it gets no release.
        if ! $live && ! $staged_now; then
            note "${tag}: tag exists, version not live and not staged in this run, no release"
            continue
        fi

        notes=$(changelog_section "${dir}/CHANGELOG.md" "$version")
        [[ -n "$notes" ]] || notes="\`${name}@${version}\`. This version has no CHANGELOG.md entry."
        {
            $live || staged_note "$name" "$version"
            printf '%s\n' "$notes"
        } > "$file"
        local flags=(--repo "$GITHUB_REPOSITORY" --verify-tag --title "$tag" --notes-file "$file")
        [[ "$version" == *-* ]] && flags+=(--prerelease)
        if gh release create "$tag" "${flags[@]}" > /dev/null; then
            if $live; then ok "Created release ${tag}"; else ok "Created release ${tag} (staged, not live)"; pending=true; fi
        else
            fail "Could not create release ${tag}"; failures=$((failures + 1))
        fi
    done 3< <(packages)

    rm -f "$file"
    [[ -n "${GITHUB_OUTPUT:-}" ]] && echo "pending=${pending}" >> "$GITHUB_OUTPUT"
    [[ $failures -eq 0 ]]
}

# FOLLOWUP_ATTEMPT is 0 from release.yml (which starts a chain only when it
# staged something) and N from the Nth follow-up run. The wait timer is
# checked first: without it every run would start the next one at once.
cmd_followup() {
    local attempt="${FOLLOWUP_ATTEMPT:-0}" staged="${STAGED_PACKAGES:-}" timer
    [[ "$attempt" =~ ^[0-9]+$ ]] || { fail "FOLLOWUP_ATTEMPT must be a number, not '${attempt}'"; return 1; }
    if [[ $attempt -eq 0 ]] && ! jq -e 'length > 0' <<< "${staged:-[]}" > /dev/null 2>&1; then
        note "Nothing staged in this run, no follow-up"
        return 0
    fi
    if [[ $attempt -ge $FOLLOWUP_MAX ]]; then
        note "Still staged after ${FOLLOWUP_MAX} checks. After approving, run: gh workflow run release.yml"
        summary "Still staged after ${FOLLOWUP_MAX} checks. After you approve it, run \`gh workflow run release.yml\` to update the release."
        return 0
    fi
    timer=$(gh api "repos/${GITHUB_REPOSITORY}/environments/${FOLLOWUP_ENV}" \
        --jq '[.protection_rules[]? | select(.type == "wait_timer") | .wait_timer] | max // 0' 2> /dev/null)
    if ! [[ "$timer" =~ ^[0-9]+$ ]] || [[ $timer -lt 1 ]]; then
        warn "Environment ${FOLLOWUP_ENV} has no wait timer, so no follow-up (run ./init.sh). After approving, run: gh workflow run release.yml"
        return 0
    fi
    if gh workflow run "$FOLLOWUP_WORKFLOW" --repo "$GITHUB_REPOSITORY" --ref main \
            -f attempt="$((attempt + 1))" > /dev/null; then
        ok "Checking again in ${timer} minutes (check $((attempt + 1)) of ${FOLLOWUP_MAX})"
    else
        warn "Could not start ${FOLLOWUP_WORKFLOW}. After approving, run: gh workflow run release.yml"
    fi
}

# ==============================================================================
# setup (maintainer, local). Every step reads state first and acts on the gap.
# ==============================================================================
version_ge() { [[ "$(printf '%s\n' "$2" "$1" | sort -t. -k1,1n -k2,2n -k3,3n | head -1)" == "$2" ]]; }

npm_login() {
    local have
    have=$(npm --version 2> /dev/null || echo 0)
    if version_ge "$have" "$NPM_MIN"; then NPM=(npm); else NPM=(npx --yes "$NPM_PINNED"); fi
    if ! "${NPM[@]}" whoami --registry="$REGISTRY" > /dev/null 2>&1; then
        if [[ ! -t 0 ]]; then
            fail "Not logged in to npm. Run 'npm login --auth-type=web', then re-run."
            return 1
        fi
        echo "   Log in to npm (opens the browser; your account needs 2FA):"
        "${NPM[@]}" login --auth-type=web --registry="$REGISTRY" || return 1
    fi
    NPM_USER=$("${NPM[@]}" whoami --registry="$REGISTRY")
    ok "npm: logged in as ${NPM_USER}"
}

# Once published, a release's tag cannot move or be deleted and its assets
# cannot change, and GitHub attests it. Notes stay editable, so sync can still
# remove the "staged, not live" note. A tag name of a deleted immutable release
# can never be reused, which matches the rule that a staged version number is
# spent. Not fatal: GitHub may refuse it (plan, permissions).
ensure_immutable_releases() {
    local repo="$1" path="repos/$1/immutable-releases"
    if [[ "$(gh api "$path" --jq .enabled 2> /dev/null)" == true ]]; then
        ok "Immutable releases: already on"
    elif $CHECK; then
        pending "Immutable releases: off -> on"
    elif gh api -X PUT "$path" > /dev/null 2>&1; then
        ok "Immutable releases: on (tags and assets locked once published)"
    else
        warn "Could not turn on immutable releases. Turn it on in Settings > General > Releases"
    fi
}

# True when the environment exists and admits deployments from main only.
environment_ready() {
    [[ "$(gh api "repos/$1/environments/$2/deployment-branch-policies" \
        --jq '.branch_policies[] | [.id, .name, .type] | @tsv' 2> /dev/null | cut -f2,3)" == $'main\tbranch' ]]
}

# The trust config names this environment, and the environment admits only
# main. A workflow edited on another branch can still mint an OIDC token, but
# npm rejects it because the token has no matching environment claim.
# Also used for the follow-up environment, with its wait timer in $3.
ensure_environment() {
    local repo="$1" env="$2" settings="${3:-}" path
    [[ -n "$settings" ]] || settings='{}'
    path="repos/${repo}/environments/${env}"
    if $CHECK; then
        if environment_ready "$repo" "$env"; then
            ok "GitHub environment ${env}: deployments from main only"
        else
            pending "GitHub environment ${env}: created or limited to deployments from main"
        fi
        return 0
    fi
    if ! jq -c '. + {deployment_branch_policy: {protected_branches: false, custom_branch_policies: true}}' <<< "$settings" \
            | gh api -X PUT "$path" --input - > /dev/null; then
        fail "Could not configure GitHub environment ${env}"
        return 1
    fi
    # Reconcile the policy list to exactly the branch main: any other branch
    # or tag could dispatch an edited release.yml and pass the npm check.
    local policies id name type has_main=false
    if ! policies=$(gh api "${path}/deployment-branch-policies" \
            --jq '.branch_policies[] | [.id, .name, .type] | @tsv'); then
        fail "Could not read the deployment policies of ${env}"
        return 1
    fi
    while IFS=$'\t' read -r -u 3 id name type; do
        [[ -n "$id" ]] || continue
        if [[ "$name" == main && "$type" == branch ]]; then has_main=true; continue; fi
        gh api -X DELETE "${path}/deployment-branch-policies/${id}" > /dev/null \
            || { fail "Could not remove deployment policy ${type} ${name} from ${env}"; return 1; }
        note "Removed deployment policy ${type} ${name} from ${env}"
    done 3<<< "$policies"
    if ! $has_main; then
        gh api -X POST "${path}/deployment-branch-policies" -f name=main -f type=branch > /dev/null \
            || { fail "Could not limit ${env} to main"; return 1; }
    fi
    ok "GitHub environment ${env}: deployments from main only"
}

# absent | ours | taken | error. Only E404 means absent: a network or auth
# error must never lead to staging a bootstrap stub.
package_state() {
    local name="$1" rc
    npm_versions "$name" > /dev/null 2>&1
    rc=$?
    case $rc in
        3) echo absent; return ;;
        0) ;;
        *) echo error; return ;;
    esac
    if "${NPM[@]}" access list collaborators "$name" --json --registry="$REGISTRY" 2> /dev/null \
        | jq -e --arg me "$NPM_USER" 'has($me) and (.[$me] | test("write"))' > /dev/null; then
        echo ours
    else
        echo taken
    fi
}

# `npm trust` needs an existing package, and CI cannot create one before a
# trust config exists. Staging a throwaway stub with the maintainer's login
# makes npm create the package (public placeholder 0.0.0-stage). The stub is
# rejected right away, so the staging queue holds only real releases.
bootstrap_package() {
    local repo="$1" name="$2" tmp version until n attempt staged=false
    until=$(unpublish_block_until "$name")
    if [[ -n "$until" ]]; then
        fail "npm unpublished ${name} and refuses the name until ${until} (npm's 24-hour rule). Re-run ./init.sh after that."
        return 1
    fi
    n=$(next_bootstrap_number "$name")
    note "${name} is not on npm yet. Staging a placeholder (${BOOTSTRAP_PREFIX}${n}) makes npm create it. No code is published."
    ask "Create ${name} on npm now?"
    local rc=$?
    if [[ $rc -ne 0 ]]; then
        [[ $rc -eq 1 ]] && fail "Skipped ${name}: CI cannot stage it until it exists on npm"
        return 1
    fi
    # npm may refuse a placeholder number it saw before without saying so
    # anywhere we can read: on a refusal, try the next number.
    tmp=$(mktemp -d)
    for attempt in 1 2 3; do
        version="${BOOTSTRAP_PREFIX}${n}"
        jq -n --arg n "$name" --arg v "$version" --arg r "git+https://github.com/${repo}.git" \
            '{name: $n, version: $v, description: "Reserved. Releases come from GitHub Actions.",
              repository: {type: "git", url: $r}}' > "$tmp/package.json"
        if (cd "$tmp" && "${NPM[@]}" stage publish --tag bootstrap --access public --registry="$REGISTRY"); then
            staged=true
            break
        fi
        until=$(unpublish_block_until "$name")
        if [[ -n "$until" ]]; then
            rm -rf "$tmp"
            fail "npm refuses ${name} until ${until}: it was unpublished less than 24 hours ago. Re-run ./init.sh after that."
            return 1
        fi
        n=$((n + 1))
        [[ $attempt -lt 3 ]] && note "npm refused ${version}. Trying ${BOOTSTRAP_PREFIX}${n}."
    done
    rm -rf "$tmp"
    if ! $staged; then
        fail "Could not create ${name} on npm (tried 3 placeholder versions)"
        return 1
    fi
    # The staged placeholder is what keeps a new package on npm: rejecting it
    # before a real version is live unpublishes the package and blocks the
    # name for 24 hours. `approve` and later setup runs remove it.
    ok "npm package ${name} created (placeholder ${version}, staged, no code)"
    note "Leave the placeholder staged. It is removed after the first release is live."
}

# The N for the next 0.0.0-bootstrap.N. npm keeps no public record of a
# rejected placeholder, so the registry cannot list the numbers used before.
# What it does keep: time.unpublished when the package was deleted, which
# means at least one earlier life (and placeholder). Start past that, and past
# every placeholder number npm does list.
next_bootstrap_number() {
    local name="$1" doc max lives
    doc=$(registry_doc "$name")
    max=$({ jq -r '(.time // {}) | (keys[]?, .unpublished.versions[]?)' <<< "$doc"
            "${NPM[@]}" stage list "$name" --json --registry="$REGISTRY" | jq -r '.[]?.version'
          } 2> /dev/null | sed -n "s/^${BOOTSTRAP_PREFIX//./\\.}\([0-9][0-9]*\)$/\1/p" | sort -n | tail -1)
    lives=0
    jq -e '.time.unpublished.time != null' <<< "$doc" > /dev/null 2>&1 && lives=1
    max=$(( ${max:--1} + 1 ))
    echo $(( max > lives ? max : lives ))
}

# Rejects staged placeholders, but only once a real version is live: before
# that, rejecting the placeholder unpublishes the package.
cleanup_bootstrap() {
    local name="$1" versions ids id
    versions=$(npm_versions "$name") || return 0
    if [[ "$(real_versions "$versions")" == "[]" ]]; then
        note "${name}: placeholder stays staged until the first release is live"
        return 0
    fi
    ids=$("${NPM[@]}" stage list "$name" --json --registry="$REGISTRY" 2> /dev/null \
        | jq -r --arg b "$BOOTSTRAP_PREFIX" '.[]? | select(.version | startswith($b)) | .id')
    for id in $ids; do
        ask "Remove the ${name} placeholder from npm's staging area (stage ${id})?" || continue
        # No redirection: npm asks for 2FA in the browser only on a terminal.
        if npm_2fa stage reject "$id" --registry="$REGISTRY"; then
            ok "${name}: placeholder removed"
        else
            warn "${name}: could not remove the placeholder. Later: npm stage reject ${id}"
        fi
    done
}

# Checks a one-time password and keeps it for npm_2fa. Never prints it.
set_otp() {
    if ! [[ "$1" =~ ^[0-9]{6,8}$ ]]; then
        fail "--otp takes the digits from your authenticator app, for example --otp 123456"
        return 2
    fi
    OTP="$1"
}

# Runs an npm command that needs 2FA. Without a one-time password npm asks
# in the browser, which works only on a terminal.
npm_2fa() {
    if [[ -z "$OTP" ]]; then "${NPM[@]}" "$@"; return; fi
    NPM_CONFIG_OTP="$OTP" "${NPM[@]}" "$@" && return 0
    note "A one-time password works for about 30 seconds. If npm refused it, run this again with a new one."
    return 1
}

# Approves exactly the staged version that package.json has on main, so a
# placeholder is never approved by mistake, then removes the placeholder.
cmd_approve() {
    local dir name version ids id failed=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --yes) ASSUME_YES=true ;;
            --otp) set_otp "${2:-}" || return 2; shift ;;
            --otp=*) set_otp "${1#--otp=}" || return 2 ;;
            *) fail "Unknown option: $1"; return 2 ;;
        esac
        shift
    done
    npm_login || return 1
    while IFS=$'\t' read -r -u 3 dir name version; do
        [[ -n "$name" ]] || continue
        ids=$("${NPM[@]}" stage list "$name" --json --registry="$REGISTRY" 2> /dev/null \
            | jq -r --arg v "$version" '.[]? | select(.version == $v) | .id')
        if [[ -z "$ids" ]]; then
            note "${name}@${version}: nothing staged"
        fi
        for id in $ids; do
            if npm_2fa stage approve "$id" --registry="$REGISTRY"; then
                ok "${name}@${version} is live"
            else
                fail "Could not approve ${name}@${version} (stage ${id})"; failed=$((failed + 1))
            fi
        done
        cleanup_bootstrap "$name"
    done 3< <(packages)
    [[ $failed -eq 0 ]]
}

# CI, before changesets reads the registry: an unpublished package makes
# `changeset` fail with ERR_PNPM_UNPUBLISHED_PKG and no hint at the fix.
cmd_registry() {
    local dir name version until failed=0
    while IFS=$'\t' read -r -u 3 dir name version; do
        [[ -n "$name" ]] || continue
        is_unpublished "$name" || continue
        until=$(unpublish_block_until "$name")
        if [[ -n "$until" ]]; then
            fail "npm unpublished ${name}. npm refuses the name until ${until}; after that, run ./init.sh locally, then re-run this workflow."
            summary "- npm unpublished \`${name}\` and refuses the name until ${until}. After that, run \`./init.sh\` locally and re-run this workflow."
        else
            fail "npm unpublished ${name}. Run ./init.sh locally to create it again, then re-run this workflow."
            summary "- npm unpublished \`${name}\`. Run \`./init.sh\` locally to create it again, then re-run this workflow."
        fi
        failed=$((failed + 1))
    done 3< <(packages)
    [[ $failed -eq 0 ]]
}

# Stage-only trust between the package and this repo's workflow and
# environment. A matching config that also allows direct publish is refused.
ensure_trust() {
    local repo="$1" name="$2" configs match id
    # `npm trust list --json` prints one JSON object per config, not an array.
    configs=$("${NPM[@]}" trust list "$name" --json --registry="$REGISTRY" 2> /dev/null | jq -s '.' 2> /dev/null) \
        || configs='[]'
    [[ -n "$configs" ]] || configs='[]'
    match=$(jq -c --arg r "$repo" --arg f "$WORKFLOW_FILE" --arg e "$WORKFLOW_ENV" \
        '[.[] | select(.type == "github" and ((.repository // "") | ascii_downcase) == ($r | ascii_downcase)
                       and .file == $f and .environment == $e)] | first // empty' <<< "$configs")
    if [[ -n "$match" ]]; then
        id=$(jq -r '.id' <<< "$match")
        if jq -e --arg p "$PUBLISH_PERMISSION" '(.permissions // []) | index($p) != null' <<< "$match" > /dev/null; then
            fail "${name}: the trusted publisher also allows direct 'npm publish'. Revoke it, then re-run:"
            note "npm trust revoke ${name} --id ${id}"
            return 1
        fi
        if ! jq -e --arg p "$STAGE_PERMISSION" '(.permissions // []) | index($p) != null' <<< "$match" > /dev/null; then
            fail "${name}: the trusted publisher does not allow 'npm stage publish'. Revoke it, then re-run:"
            note "npm trust revoke ${name} --id ${id}"
            return 1
        fi
        ok "${name}: trusted publisher configured (stage only)"
        return 0
    fi

    if ! npm_2fa trust github "$name" --repo "$repo" --file "$WORKFLOW_FILE" \
            --env "$WORKFLOW_ENV" --allow-stage-publish --yes --registry="$REGISTRY"; then
        fail "Could not create the trusted publisher for ${name}"
        jq -r '.[] | "   existing config \(.id): \(.repository // "?") \(.file // "?") env=\(.environment // "-")"' <<< "$configs"
        return 1
    fi
    ok "${name}: trusted publisher created (stage only): .github/workflows/${WORKFLOW_FILE}, environment ${WORKFLOW_ENV}"
}

# With OIDC in place no token needs to publish: require 2FA, disallow tokens.
harden_package() {
    if npm_2fa access set mfa=publish "$1" --registry="$REGISTRY"; then
        ok "$1: publishing requires 2FA, tokens disallowed"
    else
        warn "$1: set it on npmjs.com > $1 > Settings > Publishing access"
    fi
}

# --github-only stops before npm: it needs no npm login, so an agent or a CI
# job can run it. --check does the same and only reports (exit 1 when
# something would change).
cmd_setup() {
    local repo dir name version url failed=0 count=0 github_only=false
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --yes) ASSUME_YES=true ;;
            --github-only) github_only=true ;;
            --check) CHECK=true ;;
            --otp) set_otp "${2:-}" || return 2; shift ;;
            --otp=*) set_otp "${1#--otp=}" || return 2 ;;
            *) fail "Unknown option: $1"; return 2 ;;
        esac
        shift
    done
    detect_workflow || return 1
    repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner) || { fail "Could not read the GitHub repository"; return 1; }
    ensure_immutable_releases "$repo"
    ensure_environment "$repo" "$WORKFLOW_ENV" || return 1
    # GitHub Free, Pro and Team allow wait timers only on public repositories,
    # so on a private one a run usually cannot create this environment.
    if $CHECK && ! environment_ready "$repo" "$FOLLOWUP_ENV" \
            && [[ "$(gh api "repos/${repo}" --jq .private 2> /dev/null)" == true ]]; then
        warn "No ${FOLLOWUP_ENV} environment: GitHub Free, Pro and Team allow wait timers only on public repositories. A run still tries to create it."
    else
        ensure_environment "$repo" "$FOLLOWUP_ENV" "{\"wait_timer\":${FOLLOWUP_WAIT}}" \
            || warn "No ${FOLLOWUP_ENV} environment (GitHub Free, Pro and Team allow wait timers only on public repositories): releases still say \"staged\" until the next push to main or \`gh workflow run release.yml\`"
    fi
    if $CHECK; then [[ $PENDING -eq 0 ]]; return; fi
    if $github_only; then return 0; fi
    npm_login || return 1

    while IFS=$'\t' read -r -u 3 dir name version; do
        [[ -n "$name" ]] || continue
        count=$((count + 1))
        echo " ${name}@${version} (${dir})"
        url=$(repository_url "$dir")
        if [[ "$(normalize_repo_url "$url")" != "https://github.com/${repo}" ]]; then
            fail "${name}: repository.url is '${url}', not https://github.com/${repo}. Run ./init.sh first."
            failed=$((failed + 1)); continue
        fi
        case "$(package_state "$name")" in
            ours) ok "npm package ${name} exists" ;;
            absent) bootstrap_package "$repo" "$name" || { failed=$((failed + 1)); continue; } ;;
            taken) fail "npm package ${name} belongs to someone else. Pick another name in package.json."
                failed=$((failed + 1)); continue ;;
            *) fail "Could not check ${name} on npm (not a 404). Check your network and npm login, then re-run."
                failed=$((failed + 1)); continue ;;
        esac
        ensure_trust "$repo" "$name" || { failed=$((failed + 1)); continue; }
        harden_package "$name"
        cleanup_bootstrap "$name"
    done 3< <(packages)

    [[ $count -gt 0 ]] || warn "No public packages found (every package.json is private)"
    [[ $failed -eq 0 ]]
}

main() {
    local cmd="${1:-}"
    [[ $# -gt 0 ]] && shift
    command -v jq > /dev/null || { fail "jq is required"; exit 1; }
    case "$cmd" in
        setup) cmd_setup "$@" ;;
        preflight) cmd_preflight ;;
        guard) cmd_guard ;;
        sync) cmd_sync ;;
        approve) cmd_approve "$@" ;;
        registry) cmd_registry ;;
        followup) cmd_followup ;;
        packages) packages ;;
        workflow) detect_workflow && printf '%s\t%s\n' "$WORKFLOW_FILE" "$WORKFLOW_ENV" ;;
        *) echo "usage: scripts/release.sh setup [--yes|--github-only|--check|--otp <code>]|approve [--yes|--otp <code>]|preflight|guard|registry|sync|followup|packages|workflow" >&2; exit 2 ;;
    esac
}

main "$@"
