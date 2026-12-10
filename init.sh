#!/bin/bash

# TypeScript Library Template Initialization Script
# Configures repository settings, branch protection, and GitHub features

set -uo pipefail

# Colors and formatting
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly PURPLE='\033[0;35m'
readonly CYAN='\033[0;36m'
readonly WHITE='\033[1;37m'
readonly GRAY='\033[0;90m'
readonly NC='\033[0m' # No Color
readonly BOLD='\033[1m'

# Unicode symbols
readonly CHECK="✓"
readonly CROSS="✗"
readonly DIAMOND="✦"
readonly SPINNER_CHARS="⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"

# Global variables
OWNER=""
REPO_NAME=""
REPO_URL=""
REPO_VISIBILITY=""

# Release setup
SKIP_NPM=false
ASSUME_YES=false
PKG_PUSHED=false
PUSHED_SHA=""
NPM_READY=false
RELEASE_WORKFLOW=""

is_tty() { [[ -t 0 && -t 1 ]]; }

# ask "Question" Y|N -> 0 for yes, 1 for no, 2 when nobody can answer.
# --yes takes the default. Without a terminal and without --yes, the prompt
# fails loudly instead of answering for the user.
ask() {
    local question="$1" default="$2" reply
    if $ASSUME_YES; then [[ "$default" == "Y" ]]; return; fi
    if ! is_tty; then
        warning "'${question}' needs an answer, but this is not a terminal. Re-run in a terminal, or pass --yes to take the defaults."
        return 2
    fi
    read -r -p " ${question} [$([[ $default == Y ]] && echo Y/n || echo y/N)] " reply
    [[ "${reply:-$default}" =~ ^[Yy] ]]
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --skip-npm) SKIP_NPM=true ;;
            --yes) ASSUME_YES=true ;;
            *) error "Unknown option: $1 (supported: --skip-npm, --yes)" ;;
        esac
        shift
    done
}

# Simple logging
success() {
    echo -e " ${GREEN}${CHECK}${NC} $1"
}

warning() {
    echo -e " ${YELLOW}!${NC} $1"
}

error() {
    echo -e " ${YELLOW}${CROSS}${NC} $1"
    echo
    echo " For help: https://cli.github.com/manual"
    exit 1
}

# Graceful error handling for non-critical operations
handle_error() {
    local operation="$1"
    local error_msg="$2"
    echo -e " ${YELLOW}!${NC} ${operation} failed: ${error_msg}"
    echo -e " ${GRAY}→ Continuing with remaining setup steps...${NC}"
    echo
}

# Log detailed errors with beautiful formatting
log_error() {
    local operation="$1"
    local error_file="$2"
    if [[ -f "$error_file" && -s "$error_file" ]]; then
        echo -e " ${YELLOW}!${NC} ${operation} failed with details:"
        
        # Get terminal width and calculate box width
        local term_width=$(tput cols 2>/dev/null || echo 80)
        local box_width=$((term_width - 4))  # Account for padding
        
        # Create top border
        local border=$(printf '─%.0s' $(seq 1 $box_width))
        echo -e " ${GRAY}┌${border}┐${NC}"
        # Process each line with text balancing
        while IFS= read -r line; do
            # Break long lines into balanced chunks
            if [[ ${#line} -le $((box_width - 2)) ]]; then
                # Single line fits
                printf " ${GRAY}│${NC} %-*s ${GRAY}│${NC}\n" $((box_width - 2)) "$line"
            else
                # Multi-line text balancing
                local words=($line)
                local current_line=""
                local lines=()
                
                for word in "${words[@]}"; do
                    if [[ ${#current_line} -eq 0 ]]; then
                        current_line="$word"
                    elif [[ $((${#current_line} + ${#word} + 1)) -le $((box_width - 2)) ]]; then
                        current_line="$current_line $word"
                    else
                        lines+=("$current_line")
                        current_line="$word"
                    fi
                done
                [[ -n "$current_line" ]] && lines+=("$current_line")
                
                # Balance the lines by redistributing words if needed
                if [[ ${#lines[@]} -gt 1 ]]; then
                    local total_chars=0
                    for balanced_line in "${lines[@]}"; do
                        total_chars=$((total_chars + ${#balanced_line}))
                    done
                    local avg_chars=$((total_chars / ${#lines[@]}))
                    
                    # Simple balancing: if last line is much shorter, redistribute
                    local last_idx=$((${#lines[@]} - 1))
                    local last_line="${lines[$last_idx]}"
                    if [[ ${#last_line} -lt $((avg_chars / 2)) && ${#lines[@]} -gt 1 ]]; then
                        local prev_idx=$((${#lines[@]} - 2))
                        local prev_line="${lines[$prev_idx]}"
                        local prev_words=($prev_line)
                        local last_words=($last_line)
                        
                        if [[ ${#prev_words[@]} -gt 2 ]]; then
                            local prev_word_idx=$((${#prev_words[@]} - 1))
                            local move_word="${prev_words[$prev_word_idx]}"
                            unset prev_words[$prev_word_idx]
                            lines[$prev_idx]="${prev_words[*]}"
                            lines[$last_idx]="$move_word ${last_words[*]}"
                        fi
                    fi
                fi
                
                # Print balanced lines
                for balanced_line in "${lines[@]}"; do
                    printf " ${GRAY}│${NC} %-*s ${GRAY}│${NC}\n" $((box_width - 2)) "$balanced_line"
                done
            fi
        done < "$error_file"
        
        # Create bottom border
        echo -e " ${GRAY}└${border}┘${NC}"
        echo -e " ${GRAY}→ Continuing with remaining setup steps...${NC}"
        echo
    else
        handle_error "$operation" "Unknown error occurred"
    fi
}

# Minimal separator
separator() {
    echo -e " ${PURPLE}${DIAMOND}─────────────────────────${DIAMOND}${NC}"
}

# Spinner with minimal output
spinner() {
    local pid=$1
    local message=$2
    local i=0
    
    while kill -0 $pid 2>/dev/null; do
        local spinner_char="${SPINNER_CHARS:$i:1}"
        printf "\r ${PURPLE}${spinner_char}${NC} %s" "$message"
        i=$(( (i+1) % ${#SPINNER_CHARS} ))
        sleep 0.08
    done
    # Clear the entire line properly
    printf "\r%*s\r" $((${#message} + 10)) ""
}

# Check prerequisites
check_prerequisites() {
    # Check if gh CLI is installed
    if ! command -v gh &> /dev/null; then
        error "GitHub CLI not found. Install from: https://cli.github.com/"
    fi
    
    command -v jq &> /dev/null || error "jq not found. Install from: https://jqlang.org/"
    command -v npm &> /dev/null || error "npm not found. Install Node.js 22.14+ from: https://nodejs.org/"
    command -v corepack &> /dev/null || error "corepack not found. Install Node.js 22.14+ from: https://nodejs.org/"

    # Check if user is authenticated
    if ! gh auth status &> /dev/null; then
        error "Not authenticated. Run: gh auth login"
    fi
    
    # Check if we're in a git repository
    if ! git rev-parse --git-dir &> /dev/null; then
        error "Not in a git repository"
    fi
    
    # Get repository info
    REPO_INFO=$(gh repo view --json owner,name,url,visibility 2>/dev/null || echo "")
    if [[ -z "$REPO_INFO" ]]; then
        error "Unable to determine repository information"
    fi
    
    OWNER=$(echo "$REPO_INFO" | jq -r '.owner.login')
    REPO_NAME=$(echo "$REPO_INFO" | jq -r '.name')
    REPO_URL=$(echo "$REPO_INFO" | jq -r '.url')
    REPO_VISIBILITY=$(echo "$REPO_INFO" | jq -r '.visibility')
    
    echo " Repository: ${OWNER}/${REPO_NAME}"
}

# Configure repository settings with parallel execution
configure_repository() {
    # Create temp files for parallel execution
    local repo_settings_file=$(mktemp)
    local actions_file=$(mktemp)
    
    # Start parallel tasks
    {
        gh api -X PATCH repos/${OWNER}/${REPO_NAME} \
            -f has_wiki=false \
            -f has_projects=false \
            -f allow_squash_merge=false \
            -f allow_merge_commit=false \
            -f allow_rebase_merge=true \
            -f delete_branch_on_merge=true \
            > "$repo_settings_file" 2>&1
        echo $? > "${repo_settings_file}.exit"
    } &
    local repo_pid=$!
    
    {
        gh api repos/${OWNER}/${REPO_NAME}/actions/permissions --jq '.enabled' \
            > "$actions_file" 2>&1
        echo $? > "${actions_file}.exit"
    } &
    local actions_pid=$!
    
    # Show spinner for the longer operation
    spinner $repo_pid "Configuring repository settings..."
    wait $repo_pid
    
    # Check repository settings result
    local repo_exit_code=$(cat "${repo_settings_file}.exit" 2>/dev/null || echo "1")
    if [[ $repo_exit_code -eq 0 ]]; then
        success "Repository settings configured"
        echo " Wikis: disabled, Projects: disabled"
        echo " Merge methods: rebase only (repository level)"
        echo " Auto-delete branches: enabled"
    else
        log_error "Repository settings" "$repo_settings_file"
    fi
    
    # Wait for actions check and process result
    wait $actions_pid
    local actions_status=$(cat "$actions_file" 2>/dev/null || echo "unknown")
    
    case $actions_status in
        "true")
            success "GitHub Actions enabled"
            ;;
        "false")
            warning "GitHub Actions disabled"
            ;;
        *)
            handle_error "GitHub Actions verification" "Unable to determine status"
            ;;
    esac
    
    # Cleanup temp files
    rm -f "$repo_settings_file" "${repo_settings_file}.exit" "$actions_file" "${actions_file}.exit"
}

# Create repository ruleset
create_ruleset() {
    # Check if ruleset already exists
    if gh api repos/${OWNER}/${REPO_NAME}/rulesets --jq '.[].name' 2>/dev/null | grep -q "Main Branch Protection" 2>/dev/null; then
        success "Branch protection ruleset already exists"
        echo " Target branch: main"
        echo " Pull requests: required (1 approval)"
        echo " Merge methods: rebase only (ruleset level)"
        echo " Linear history: enforced"
        echo " Force pushes: blocked"
        echo " Stale reviews: auto-dismissed"
        echo " Bypass: repository admins allowed"
        return
    fi
    
    # Create temporary JSON file
    local ruleset_file=$(mktemp)
    
    # Get current user ID for bypass configuration
    local current_user_id=$(gh api user --jq '.id' 2>/dev/null || echo "")
    local current_user=$(gh api user --jq '.login' 2>/dev/null || echo "")
    
    cat > "$ruleset_file" << EOF
{
  "name": "Main Branch Protection",
  "target": "branch",
  "enforcement": "active",
  "conditions": {
    "ref_name": {
      "include": ["refs/heads/main"],
      "exclude": []
    }
  },
  "rules": [
    {
      "type": "pull_request",
      "parameters": {
        "require_code_owner_review": false,
        "require_last_push_approval": false,
        "dismiss_stale_reviews_on_push": true,
        "required_approving_review_count": 1,
        "required_review_thread_resolution": false,
        "allowed_merge_methods": ["rebase"]
      }
    },
    {
      "type": "non_fast_forward"
    },
    {
      "type": "required_linear_history"
    }
  ],
  "bypass_actors": [
    {
      "actor_type": "RepositoryRole",
      "bypass_mode": "always",
      "actor_id": 5
    }
  ]
}
EOF
    
    # Apply ruleset
    local ruleset_error_file=$(mktemp)
    {
        gh api -X POST repos/${OWNER}/${REPO_NAME}/rulesets \
            -H "Accept: application/vnd.github+json" \
            -H "X-GitHub-Api-Version: 2022-11-28" \
            --input "$ruleset_file" \
            > /dev/null 2>"$ruleset_error_file"
        echo $? > "${ruleset_error_file}.exit"
    } &
    local pid=$!
    spinner $pid "Creating branch protection ruleset..."
    wait $pid
    local exit_code=$(cat "${ruleset_error_file}.exit" 2>/dev/null || echo "1")
    
    if [[ $exit_code -eq 0 ]]; then
        success "Branch protection ruleset created"
        echo " Target branch: main"
        echo " Pull requests: required (1 approval)"
        echo " Merge methods: rebase only (ruleset level)"
        echo " Linear history: enforced"
        echo " Force pushes: blocked"
        echo " Stale reviews: auto-dismissed"
        echo " Bypass: repository admins allowed"
    else
        log_error "Branch protection ruleset" "$ruleset_error_file"
    fi
    
    rm -f "$ruleset_file" "$ruleset_error_file" "${ruleset_error_file}.exit"
}


# The release workflow opens the Version Packages PR with GITHUB_TOKEN, and
# GitHub refuses that unless this repository setting is on. The default token
# stays read-only; release.yml asks for more per job.
configure_release_pr_permissions() {
    local out; out=$(mktemp)
    if gh api -X PUT "repos/${OWNER}/${REPO_NAME}/actions/permissions/workflow" \
            -f default_workflow_permissions=read \
            -F can_approve_pull_request_reviews=true > /dev/null 2> "$out"; then
        success "GitHub Actions may open the Version Packages PR"
        echo " Default workflow token: read-only"
        echo -e " ${GRAY}This setting is repository-wide: any workflow with 'pull-requests: write' can now approve PRs.${NC}"
        echo -e " ${GRAY}With more than one maintainer, add a CODEOWNERS rule for .github/ and require code owner review.${NC}"
    else
        log_error "Actions workflow permissions" "$out"
        echo -e " ${GRAY}→ Organization repos: allow it under the organization's Settings > Actions first${NC}"
    fi
    rm -f "$out"
}

# Writes the instance-specific fields of package.json from `gh repo view`.
# npm provenance and trusted publishing need repository.url to match this
# GitHub repository exactly. Re-runs keep a name chosen earlier.
configure_package_json() {
    local template_name="good-typescript-library-template"
    local current default name
    current=$(jq -r '.name' package.json)
    if [[ "$current" != "$template_name" ]]; then default="$current"; else default="$REPO_NAME"; fi

    if is_tty && ! $ASSUME_YES; then
        read -r -p " npm package name [${default}]: " name
        name="${name:-$default}"
    elif [[ "$current" != "$template_name" ]] || $ASSUME_YES; then
        name="$default"
    else
        error "The npm package name needs an answer, but this is not a terminal. Re-run in a terminal, or pass --yes to use '${default}'."
    fi
    if ! [[ "$name" =~ ^(@[a-z0-9][a-z0-9._~-]*/)?[a-z0-9][a-z0-9._~-]*$ && ${#name} -le 214 ]]; then
        error "Invalid npm package name: ${name}"
    fi

    local tmp; tmp=$(mktemp)
    jq --arg name "$name" \
       --arg repo "git+https://github.com/${OWNER}/${REPO_NAME}.git" \
       --arg home "https://github.com/${OWNER}/${REPO_NAME}#readme" \
       --arg bugs "https://github.com/${OWNER}/${REPO_NAME}/issues" '
        .name = $name
        | .repository = {type: "git", url: $repo}
        | .homepage = $home
        | .bugs = {url: $bugs}
        | if (.description // "" | test("template"; "i")) then .description = "" else . end
    ' package.json > "$tmp" && mv "$tmp" package.json

    if git diff --quiet -- package.json; then
        success "package.json already initialized"
    else
        success "package.json initialized"
    fi
    echo " Name: ${name}"
    echo " Repository: https://github.com/${OWNER}/${REPO_NAME}"
    if [[ "$REPO_VISIBILITY" != "PUBLIC" ]]; then
        warning "Repository is not public: npm stages releases without provenance attestations"
    fi
}

# scripts/release.sh setup is shared verbatim with the monorepo template:
# GitHub environment, npm login, and per package the bootstrap, the
# stage-only trusted publisher and 2FA-only publishing.
setup_npm_publishing() {
    if $SKIP_NPM; then
        warning "npm setup skipped (--skip-npm). Releases fail to stage until you re-run ./init.sh"
        return
    fi
    local args=()
    $ASSUME_YES && args+=(--yes)
    if scripts/release.sh setup "${args[@]+"${args[@]}"}"; then
        NPM_READY=true
    else
        warning "npm publishing is not fully set up. Fix the step above and re-run ./init.sh"
    fi
}

# The release workflow reads package.json from main, so the identity must be
# there before the first release. On a first run this happens before the
# ruleset exists; later runs need the admin bypass. Asks first: it pushes.
publish_package_metadata() {
    git diff --quiet -- package.json && return
    # Push exactly one metadata commit on top of origin/main, never other
    # local work: on a first run main has no ruleset yet.
    if ! git fetch -q origin main \
        || [[ "$(git rev-parse HEAD)" != "$(git rev-parse FETCH_HEAD)" ]]; then
        handle_error "Pushing package.json" "check out main at origin/main (git switch main && git pull), then re-run ./init.sh"
        return
    fi
    if ask "Commit package.json and push it to main?" Y; then
        if git add package.json \
            && git commit -q -m "chore: initialize package metadata" \
            && git push -q origin HEAD:main; then
            PUSHED_SHA=$(git rev-parse HEAD)
            PKG_PUSHED=true
            success "package.json pushed to main"
        else
            handle_error "Pushing package.json" "push it yourself (or open a PR) before the first release"
        fi
    else
        warning "Commit package.json to main before the first release"
    fi
}

# Prints the id of the release run for commit $1 and event $2 that is newer
# than run id $3. Retries for about a minute while GitHub registers the run.
find_release_run() {
    local sha="$1" event="$2" after="$3" id i
    for i in $(seq 1 30); do
        id=$(gh run list --workflow "$RELEASE_WORKFLOW" --commit "$sha" --event "$event" --limit 20 \
                --json databaseId --jq "[.[] | .databaseId | select(. > ${after})] | max // empty" 2>/dev/null)
        if [[ -n "$id" ]]; then echo "$id"; return 0; fi
        sleep 2
    done
    return 1
}

# Uses a new trust config right away (npm drops one that is unused for 2
# days) and proves the pipeline end to end while the user is here: CI stages
# the package at its current version (0.0.0) through OIDC, and the user
# approves it with 2FA. From then on, npm holds the version that is on main.
start_first_release() {
    $NPM_READY || return
    local name version missing=() sha event after run_id url
    RELEASE_WORKFLOW=$(scripts/release.sh workflow | cut -f1)
    while IFS=$'\t' read -r _ name version; do
        [[ -n "$name" ]] || continue
        [[ "$(npm view "${name}@${version}" version --registry=https://registry.npmjs.org/ 2>/dev/null)" == "$version" ]] \
            || missing+=("${name}@${version}")
    done < <(scripts/release.sh packages)
    if [[ ${#missing[@]} -eq 0 ]]; then
        success "npm already has the current version of every package"
        return
    fi

    after=0
    if $PKG_PUSHED; then
        sha="$PUSHED_SHA"; event=push
    else
        sha=$(gh api "repos/${OWNER}/${REPO_NAME}/commits/main" --jq .sha 2>/dev/null) \
            || { handle_error "Reading main" "start ${RELEASE_WORKFLOW} from the Actions tab"; return; }
        event=workflow_dispatch
        after=$(gh run list --workflow "$RELEASE_WORKFLOW" --limit 1 --json databaseId --jq '.[0].databaseId // 0' 2>/dev/null)
        gh workflow run "$RELEASE_WORKFLOW" --ref main > /dev/null 2>&1 \
            || { handle_error "Starting ${RELEASE_WORKFLOW}" "run it from the Actions tab"; return; }
    fi
    success "Release workflow started: it stages ${missing[*]} on npm"
    echo -e " ${GRAY}This first release ships the current main as ${missing[*]} and checks the whole pipeline.${NC}"

    if ! ask "Wait for it and approve with 2FA now?" Y; then
        print_approve_help
        return
    fi
    if ! run_id=$(find_release_run "$sha" "$event" "${after:-0}"); then
        handle_error "Finding the release run" "no ${RELEASE_WORKFLOW} run for ${sha:0:7} after a minute; see the Actions tab"
        print_approve_help
        return
    fi
    url=$(gh run view "$run_id" --json url --jq .url 2>/dev/null || echo "the Actions tab")
    echo " Waiting for ${url}"
    if ! gh run watch "$run_id" --exit-status > /dev/null 2>&1; then
        handle_error "Release run" "see ${url}"
        return
    fi
    # Approves exactly the version on main, never the placeholder, then
    # removes the placeholder now that a real version is live.
    scripts/release.sh approve || print_approve_help
}

print_approve_help() {
    echo -e " ${BLUE}Approve the staged release with 2FA (this skips the npm placeholder):${NC}"
    echo -e "   ${WHITE}scripts/release.sh approve${NC}"
    echo -e " ${GRAY}Never approve or reject 0.0.0-bootstrap.* yourself: rejecting it before a real${NC}"
    echo -e " ${GRAY}version is live deletes the package, and npm blocks the name for 24 hours.${NC}"
}

# No secrets are needed: npm uses OIDC and nothing pushes to main. Leftovers
# from older template versions are offered for deletion.
check_secrets() {
    local secrets_output secret
    secrets_output=$(gh secret list 2>/dev/null || echo "")
    for secret in NPM_TOKEN ACTIONS_BRANCH_PROTECTION_BYPASS; do
        if grep -q "^${secret}\b" <<< "$secrets_output"; then
            warning "Secret ${secret} is no longer used"
            if ask "Delete secret ${secret}?" N; then
                gh secret delete "$secret" > /dev/null && success "Secret ${secret} deleted"
            fi
        fi
    done
    success "No repository secrets required"
}

# Main execution
main() {
    parse_args "$@"
    echo -e "${CYAN}${BOLD}TypeScript Library Template Setup${NC}"
    echo
    separator
    echo

    # Execute setup steps
    check_prerequisites
    echo
    configure_repository
    configure_release_pr_permissions
    echo
    configure_package_json
    echo
    setup_npm_publishing
    echo
    publish_package_metadata
    create_ruleset
    echo
    start_first_release
    echo
    check_secrets

    # Final summary
    echo
    success "Installation successful!"
    echo " Repository configured for TypeScript library development"
    echo
    echo " You can now use:"
    echo "   pnpm dev              # Start development"
    echo "   pnpm test             # Run tests"
    echo "   pnpm build            # Build library"
    echo "   pnpm changeset        # Describe a change for the next release"
    echo
    echo " How releases work:"
    echo "   1. Merge PRs that include a changeset"
    echo "   2. CI opens a 'Version Packages' PR; review and merge it"
    echo "   3. CI stages the release on npm; approve it: pnpm stage approve"
    echo
    echo " Repository: ${REPO_URL}"
    echo
    separator
}

# Run main function
main "$@"
