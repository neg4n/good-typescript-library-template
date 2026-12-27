# Good TypeScript Library Template

An opinionated production-ready TypeScript library template with automated builds, testing, and releases.

And believe me. **It is good.**

> [!IMPORTANT]
> Looking for a monorepo template tailored for multi-library development, with **nx** and same features as this template?  
> [Check out `good-typescript-libraries-template`!](https://github.com/neg4n/good-typescript-libraries-template)

<img width="380" src="https://github.com/user-attachments/assets/e3ecf54c-13c4-4baa-a253-d2861d4bf4e9" />

## Features

- 📦 **Dual Package Support** - Outputs CommonJS and ESM builds
- 🛡️ **Type Safety** - Extremely strict TypeScript configuration
- 🔐 **Always up-to-date deps** - [Renovate](https://github.com/renovatebot/renovate) bot for CVE-aware automatic dependency updates
- 🧪 **Automated Testing** - Vitest with coverage reporting
- 🎨 **Code Quality** - Ultracite (oxlint + oxfmt) linting and formatting with pre-commit hooks
- 🚀 **Reviewed, staged releases** - [Changesets](https://changesets.dev) "Version Packages" PRs, staged on npm through trusted publishing (OIDC) and approved with 2FA. No npm token anywhere
- 🧊 **Immutable releases** - Once a GitHub release is published, its tag cannot move or be deleted and its files cannot change. GitHub signs an attestation for every release
- ⚙️ **CI/CD Pipeline** - GitHub Actions for testing and publishing
- 📊 **Honest language stats** - `.gitattributes` keeps the template's scripts and tool configs out of GitHub's language bar, so it shows your library's code
- 🔧 **One-Click Setup** - Automated repository configuration with `init.sh` script
    - 🏛️ **Repository rulesets** - Branch protection with linear history and PR reviews
    - 🚷 **Feature cleanup** - Disable wikis, projects, squash/merge commits
    - 🔄 **Merge restrictions** - Rebase-only workflow at repository and ruleset levels
    - 👑 **Admin bypass** - Repository administrators can bypass protection rules
    - 🔍 **Actions verification** - Ensure GitHub Actions are enabled
    - 🧊 **Immutable releases** - Turned on for the repository
    - 📦 **npm setup** - Package name, repository metadata, npm package creation and the trusted publisher
    - ♻️ **Safe to re-run** - `./init.sh --check` shows what a run would change, and a run writes only the settings that differ
- 🤖 **Agent skills** - Two [Agent Skills](https://agentskills.io) in `.agents/skills` (linked from `.claude/skills`): one re-runs `init.sh` on an existing repository, one writes the description, topics and keywords people find your library by

## Tech Stack

- **TypeScript** - Strict configuration for type safety
- **Rolldown** - Builds both CommonJS and ESM formats, minifies with oxc and bundles the `.d.ts`
- **Ultracite** - oxlint and oxfmt presets for fast linting and formatting
- **Vitest** - Testing with coverage reports
- **Husky** - Pre-commit hooks for code quality
- **Changesets** - Versioning, changelogs and the release PR
- **pnpm** - Fast package management with Corepack
- **GitHub Actions** - CI/CD pipeline

## Setup

### 1. Use the template

Run this in your terminal _[GitHub CLI](https://cli.github.com) required_

```bash
gh repo create my-typescript-library --clone --template neg4n/good-typescript-library-template --private && cd my-typescript-library
```

> [!NOTE]
> Replace `my-typescript-library` with your new library name, you can also change the visiblity of the newly created repo by passing `--public` instead of `--private`! Read more about possible options in [GitHub CLI documentation](https://cli.github.com/manual/gh_repo_create)

#### Setup via GitHub web interface

If for some reason you can't run the mentioned commands in your terminal, click the "Use this template ▾" button below (or in the top right corner of the repository page)

<a href="https://github.com/new?template_name=good-typescript-library-template&template_owner=neg4n">
<img src="https://github.com/user-attachments/assets/784be0dd-530f-4135-b042-ab59dc9124a6" width="200" />
</a>


### 2. Minimal Setup

Run the initialization script. It configures the GitHub repository and npm publishing, and you can re-run it at any time:

```bash
./init.sh
```

You need `gh` (logged in), `jq`, Node.js 22.14+ with Corepack, and an npm account with two-factor authentication.

This script will:
- 🔒 **Create repository rulesets** for branch protection (linear history, PR reviews)
- 🚫 **Disable unnecessary features** (wikis, projects, squash/merge commits)
- ⚙️ **Configure merge settings** (rebase-only workflow at repository and ruleset levels)
- 👤 **Grant admin bypass** permissions for repository administrators
- 🤖 **Let GitHub Actions open the Version Packages PR**. The default workflow token stays read-only
- 📝 **Fill in `package.json`**: asks for the npm package name and writes `repository`, `homepage` and `bugs` from this GitHub repository
- 🧊 **Turn on immutable releases**: a published release's tag and files are locked, and GitHub attests the release. Release notes stay editable
- 🏷️ **Create the `npm-publish` environment**, limited to `main`
- 📦 **Create the package on npm** if it does not exist yet. npm trusts a workflow only for an existing package, so `init.sh` stages a placeholder version (`0.0.0-bootstrap.0`) with your login. No code is published. The placeholder stays staged until the first real version is live, then `init.sh` removes it
- 🤝 **Configure npm trusted publishing**: `.github/workflows/release.yml` in this repository, environment `npm-publish`, allowed to *stage* only
- 🔐 **Lock the package down**: publishing requires 2FA, and tokens cannot publish
- 🚦 **Run the first release**: CI stages your package at `0.0.0` and you approve it with 2FA. This tests the whole pipeline while you are at the terminal, and uses the new trust config before npm expires it (after 2 days)

Sample output:

```
 Repository: alice/my-lib
 ✓ Repository settings configured
 ✓ GitHub Actions may open the Version Packages PR
 npm package name [my-lib]:
 ✓ package.json initialized (name, description, repository, homepage, bugs)
 ✓ Immutable releases: on (tags and assets locked once published)
 ✓ GitHub environment npm-publish: deployments from main only
 ✓ GitHub environment release-followup: deployments from main only
 ✓ npm: logged in as alice
 my-lib@0.0.0 (.)
   my-lib is not on npm yet. Staging a placeholder (0.0.0-bootstrap.0) makes npm create it. No code is published.
   Create my-lib on npm now? [Y/n]
 ✓ npm package my-lib created (placeholder 0.0.0-bootstrap.0, staged, no code)
   Leave the placeholder staged. It is removed after the first release is live.
 ✓ my-lib: trusted publisher created (stage only): .github/workflows/release.yml, environment npm-publish
 ✓ my-lib: publishing requires 2FA, tokens disallowed
 Commit package.json and push it to main? [Y/n]
 ✓ package.json pushed to main
 ✓ Branch protection ruleset created
 ✓ Release workflow started: it stages my-lib@0.0.0 on npm
 Wait for it and approve with 2FA now? [Y/n]
 ✓ No repository secrets required
```

Options:
- `./init.sh --check` changes nothing. It prints one `~` line for every setting a run would change, and exits 1 when there is one. It does not check the npm side, which needs a login.
- `./init.sh --skip-npm` configures only the GitHub side, including immutable releases and the release environments.
- `./init.sh --otp 123456` answers npm's 2FA with the code from your authenticator app, so no browser prompt is needed. `scripts/release.sh setup` and `scripts/release.sh approve` take it too. The scripts pass the code to npm in the environment of the commands that need 2FA, never on a command line. To keep it out of your shell history as well, set `NPM_CONFIG_OTP` and leave the option out. A code works for about 30 seconds.
- `./init.sh --yes` takes the default answer of every prompt. Without a terminal and without `--yes`, a prompt stops the script with a message.

To set up npm again later, for example after you rename the repository or the workflow, run `./init.sh` or only `scripts/release.sh setup`.

#### Running it again

`init.sh` reads each setting first and writes only the ones that differ, so you can run it on a repository that is already in use. A second run changes nothing. It keeps an existing "Main Branch Protection" ruleset as it is, and in `package.json` it keeps the name, the description, and a `homepage` or bug tracker that is not on github.com.

#### Agent skills

The template ships two [Agent Skills](https://agentskills.io) for coding agents. They live in `.agents/skills`, and `.claude/skills` is a symlink to that folder so Claude Code finds them too.

| Skill | Ask for it like this | What the agent does |
| --- | --- | --- |
| `init-settings` | "Bring this repository's settings up to date with the template" | Runs `./init.sh --check`, checks each pending change against what the repository uses, applies the GitHub side, and leaves the npm login to you |
| `init-metadata` | "Add topics and a description to this library" | Reads your other libraries for style, measures how many repositories and packages use each candidate topic, and proposes the GitHub description, topics, homepage and the `package.json` keywords |

### 3. Secrets

None. npm authenticates the release workflow through OIDC, and no CI job pushes to `main`, so there is no `NPM_TOKEN` and no branch-protection bypass token. If you upgraded from an older version of this template, `init.sh` offers to delete the old `NPM_TOKEN` and `ACTIONS_BRANCH_PROTECTION_BYPASS` secrets.

## Scripts

| Command | Description |
|---------|-------------|
| `pnpm dev` | Watch mode build |
| `pnpm build` | Production build |
| `pnpm test` | Run tests |
| `pnpm test:watch` | Watch mode testing |
| `pnpm test:coverage` | Generate coverage report |
| `pnpm lint` | Check linting and formatting |
| `pnpm lint:fix` | Fix linting and formatting issues |
| `pnpm typecheck` | TypeScript type checking |
| `pnpm changeset` | Describe a change for the next release |

## Releasing

1. **Add a changeset to your PR.** Run `pnpm changeset`, pick patch, minor or major, and write the changelog line. Commit the file in `.changeset/`.
2. **Merge the PR.** CI opens or updates a PR called **Version Packages**. It bumps `package.json`, writes `CHANGELOG.md` and deletes the used changesets. More merged changesets update the same PR.
3. **Review and merge the Version Packages PR.** It follows the same rules as any other PR (one approval, rebase merge). github-actions opened it, so you can approve it yourself. GitHub does not start `pull_request` runs for a PR that GitHub Actions opened, so the release workflow starts `test-coverage.yml` on it with `workflow_dispatch`.
4. **Approve on npm.** The merge makes CI build the package and *stage* it on npm, with provenance. CI also creates the tag (`v1.2.0`) and a GitHub release that says the version is staged, not live. The run summary lists what is waiting. Nothing is live until you approve it with 2FA:

   ```bash
   pnpm stage list                 # what is waiting
   pnpm stage download <stage-id>  # optional: inspect the exact tarball
   scripts/release.sh approve      # approves the version on main, with 2FA
   ```

   `scripts/release.sh approve` approves exactly the version in `package.json` on `main`. Use it at least for the first release: until then npm also lists the setup placeholder (`0.0.0-bootstrap.*`), and `pnpm stage approve` would offer it too. Never reject the placeholder yourself before the first release is live: for a package with no live version, npm then unpublishes the whole package and refuses the name for 24 hours. `approve` and `./init.sh` remove it once a real version is live.

   Within 30 minutes of your approval, the "staged, not live" note disappears from the GitHub release. After staging, CI starts `release-followup.yml`, which waits 30 minutes, checks npm, and starts itself again until the version is live, at most 12 times (6 hours). The wait comes from the `release-followup` environment's wait timer, which `init.sh` creates: a waiting job uses no runner and no Actions minutes, and each check takes a few seconds. Want it updated sooner, or after the 6 hours? Run `gh workflow run release.yml`.

**Rejecting a staged version.** Run `pnpm stage reject <stage-id>`. Delete the GitHub release with `gh release delete v1.2.0`, but keep the tag: it tells CI that this version number was already staged, so CI never stages it again with different contents. With immutable releases on, GitHub never lets that tag name be reused anyway. Then merge the fix with a new changeset. The next Version Packages PR moves on to the next version.

**A release run failed?** The run summary says why. `preflight` names the fix when `repository.url`, the workflow or the npm package does not match. An OIDC error in `publish` means npm does not trust the workflow for that package (a renamed repository or workflow, or an expired trust config). Run `./init.sh`, then **Re-run** the workflow. Missing tags and releases are created on the next run.

Known limits:
- A tag and a GitHub release exist from the moment CI stages a version, before anyone approves it. npm sends no approval event that CI could wait for.
- On a private repository, the note stays until the next push to `main` or `gh workflow run release.yml`, because GitHub Free, Pro and Team allow wait timers only on public repositories.
- In a workspace, when some planned versions already have tags and others do not, CI stages all of them and prints a warning.
- A repository that is not public gets no provenance attestations.
- npm drops a new trusted-publisher config that is not used within 2 days. `init.sh` uses it right away with the first release.
- If npm unpublishes a package anyway, it refuses the name for 24 hours, and no version number gets around that. `./init.sh` and the release workflow say until when; after that, `./init.sh` creates the package again with the next placeholder number.

## Renovate

`renovate.json5` already turns onboarding off, so Renovate will start opening update PRs as soon as the GitHub App is installed. Enable it like this:

1. Visit https://github.com/apps/renovate and click **Install**.
2. Choose your personal account or organization, then pick **All repos** or **Only select repos** (include this one).
3. Approve the requested permissions to finish installation. Renovate will run shortly after and open PRs based on `renovate.json5`.

Notes:
- Want to stop it? Uninstall the app or set `"enabled": false` in `renovate.json5`.
- Need custom rules (schedules, groups, automerge)? Extend `renovate.json5` - no extra onboarding PR is required.

## FAQ

#### How do I modify the merging methods?

`good-typescript-library-template` sets **rebase-only** at both repository and main branch levels. Here's how to modify this:

##### **Current Setup**
- **Repository**: Rebase merging only (squash/merge disabled)
- **Main branch ruleset**: Requires rebase merging

##### **To Change Merge Methods**

**For repository-wide changes:**
- **Settings > General > Pull Requests** - toggle merge methods

**For branch-specific changes:**
- **Settings > Rules** - edit the main branch ruleset's "Require merge type"

##### **Precedence Rules**
1. Repository settings define what's **available**
2. Rulesets add **restrictions** on top  
3. **Most restrictive wins** - if repository disallows a method but ruleset requires it, merging is **blocked**

##### **Common Modifications**
- **Allow all methods**: Enable squash/merge in repo settings + remove "Require merge type" from ruleset
- **Squash-only**: Change repo settings to squash-only OR keep current repo settings + change ruleset to require squash
- **Different rules per branch**: Create additional rulesets for other branch patterns

> [!TIP]
> Since `good-typescript-library-template` is rebase-only, you must enable other methods in repository settings before rulesets can use them.

#### How to solve pnpm lockfile error on my CI/CD?

If you're seeing this error in your CI/CD (GitHub Actions) pipeline:

```
[...]

ERR_PNPM_OUTDATED_LOCKFILE  Cannot install with "frozen-lockfile" because pnpm-lock.yaml is not up to date with <ROOT>/package.json

[...]
```

##### **Why This Happens**
This template uses `--frozen-lockfile` flag to ensure consistent installations in CI/CD. The error occurs when your `package.json` has been modified but the `pnpm-lock.yaml` hasn't been updated to match.

##### **Solution**
Run the following command locally:
```bash
pnpm install
```

This will:
1. Update your `pnpm-lock.yaml` to match your `package.json`
2. Install any new dependencies
3. Resolve version conflicts

Then commit the updated lockfile:
```bash
git add pnpm-lock.yaml
git commit -m "chore: update pnpm lockfile"
```

> [!TIP]
> This is expected behavior and ensures your CI/CD uses the exact same dependency versions as your local environment.

#### Why Linear History?

Linear history provides several benefits for library releases:

- **Clean commit history** - Easy to track changes and debug issues
- **Reviewable releases** - Every version bump arrives as its own Version Packages commit
- **Clear changelog** - Each commit represents a complete change
- **Better debugging** - `git bisect` works more effectively
- **Consistent workflow** - Forces proper PR review process

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for the development workflow, changesets, and contribution guidelines.

## License

Released under the [MIT](LICENSE) license. Copyright © 2025–2026 Igor Klepacki, trading as Enfour Digital.
