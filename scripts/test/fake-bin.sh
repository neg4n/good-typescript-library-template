#!/usr/bin/env bash
# Fake gh, npm, pnpm, git and curl for scripts/test/release.test.sh. Installed under
# each of those names on PATH. Every call is appended to "$FAKE/calls" and
# answers come from files under "$FAKE", so a test sets up state with files
# and asserts on files. Nothing here touches the network.

set -uo pipefail
tool=$(basename "$0")
printf '%s %s\n' "$tool" "$*" >> "$FAKE/calls"
# npm calls that got a one-time password through the environment.
if [[ "$tool" == npm && -n "${NPM_CONFIG_OTP:-}" ]]; then
    printf '%s %s\n' "$NPM_CONFIG_OTP" "$*" >> "$FAKE/otp"
fi

# File-safe key for package names and tags (@scope/name@1.0.0).
key() { printf '%s' "$1" | sed -e 's|/|%2F|g'; }

# Value of the argument after flag $1 in the remaining arguments.
flag() {
    local want="$1"; shift
    while [[ $# -gt 0 ]]; do
        if [[ "$1" == "$want" ]]; then echo "$2"; return; fi
        if [[ "$1" == "$want="* ]]; then echo "${1#*=}"; return; fi
        shift
    done
}

case "$tool" in
npm)
    case "${1:-}" in
    --version) cat "$FAKE/npm-version" 2> /dev/null || echo "11.21.3" ;;
    whoami) cat "$FAKE/npm-whoami" 2> /dev/null || { echo "npm error code ENEEDAUTH" >&2; exit 1; } ;;
    view)
        f="$FAKE/npm/view/$(key "$2")"
        if [[ -f "$f.err" ]]; then cat "$f.err" >&2; exit 1; fi
        if [[ -f "$f" ]]; then cat "$f"; exit 0; fi
        echo "npm error code E404" >&2
        echo "npm error 404 Not Found - GET https://registry.npmjs.org/$2 - Not found" >&2
        exit 1 ;;
    access)
        if [[ "$2" == "list" ]]; then cat "$FAKE/npm/collaborators/$(key "$4")" 2> /dev/null || echo '{}'; fi
        if [[ "$2" == "set" ]]; then echo "fake npm: 2FA prompt for access set"; fi ;;
    trust)
        if [[ "$2" == "list" ]]; then cat "$FAKE/npm/trust/$(key "$3")" 2> /dev/null; fi ;;
    stage)
        case "$2" in
        list) cat "$FAKE/npm/stage-list" 2> /dev/null || echo '[]' ;;
        publish)
            # Versions listed in "$FAKE/npm/stage-refused" are refused.
            v=$(jq -r .version package.json)
            if grep -qx "$v" "$FAKE/npm/stage-refused" 2> /dev/null; then
                echo "npm error code E403" >&2; exit 1
            fi
            cp package.json "$FAKE/staged-package.json" ;;
        reject) echo "fake npm: 2FA prompt for stage reject" ;;
        approve) echo "fake npm: 2FA prompt for stage approve" ;;
        esac ;;
    esac ;;
gh)
    if [[ "${1:-}" == "repo" ]]; then cat "$FAKE/gh-repo"; exit 0; fi
    if [[ "${1:-}" == "release" ]]; then
        tag="$3"; f="$FAKE/gh/releases/$(key "$tag")"
        case "$2" in
        view) if [[ -f "$f" ]]; then cat "$f"; else echo "release not found" >&2; exit 1; fi ;;
        create | edit)
            mkdir -p "$FAKE/gh/releases"
            cp "$(flag --notes-file "$@")" "$f" ;;
        esac
        exit 0
    fi
    if [[ "${1:-}" == "api" ]]; then
        shift
        method=GET
        if [[ "$1" == "-X" ]]; then method="$2"; shift 2; fi
        path="$1"
        case "$method $path" in
        "GET "*/git/ref/tags/*)
            tag="${path#*/git/ref/tags/}"
            if [[ -f "$FAKE/gh/tags/$(key "$tag")" ]]; then echo '{"ref":"refs/tags/'"$tag"'"}'; exit 0; fi
            if [[ -f "$FAKE/gh/api-error" ]]; then cat "$FAKE/gh/api-error" >&2; exit 1; fi
            echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
        "POST "*/git/refs)
            ref=$(flag -f "$@"); ref="${ref#ref=refs/tags/}"
            mkdir -p "$FAKE/gh/tags"
            for a in "$@"; do [[ "$a" == sha=* ]] && echo "${a#sha=}" > "$FAKE/gh/tags/$(key "$ref")"; done
            exit 0 ;;
        "GET "*/deployment-branch-policies) cat "$FAKE/gh/branch-policies" 2> /dev/null; exit 0 ;;
        # Stands in for the --jq result: the wait timer in minutes.
        # Stands in for the --jq result: true when immutable releases are on.
        "GET "*/immutable-releases) cat "$FAKE/gh/immutable" 2> /dev/null; exit 0 ;;
        "PUT "*/immutable-releases) [[ -f "$FAKE/gh/immutable-refused" ]] && exit 1; echo true > "$FAKE/gh/immutable"; exit 0 ;;
        # Stands in for the --jq result: true when the repository is private.
        "GET repos/acme/my-lib") cat "$FAKE/gh/private" 2> /dev/null; exit 0 ;;
        "GET "*/environments/release-followup) cat "$FAKE/gh/followup-timer" 2> /dev/null; exit 0 ;;
        *) cat > /dev/null 2>&1 || true; exit 0 ;;
        esac
    fi ;;
git)
    # History reads go to the real git, so a test can build a real repo.
    case "${1:-}" in log | show) PATH="$BASE_PATH" exec git "$@" ;; esac
    exit 0 ;;
pnpm) exit 0 ;;
curl)
    # Registry documents: "$FAKE/registry/<name>", else npm's 404 body.
    url="${*: -1}"; name="${url#https://registry.npmjs.org/}"; name="${name//%2f//}"
    cat "$FAKE/registry/$(key "$name")" 2> /dev/null || echo '{"error":"Not found"}' ;;
esac
