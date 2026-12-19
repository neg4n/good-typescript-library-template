---
name: init-settings
description: Brings the GitHub settings of an existing repository in line with this template by re-running init.sh without breaking what already works. Use when a repository is missing template settings such as rebase-only merges, the main branch ruleset, immutable releases or the release environments, or when asked to re-run, sync or audit init.sh.
---

# Re-run init.sh on an existing repository

`init.sh` reads each setting and writes only the ones that differ, so a second run changes nothing. It never edits code, workflows, releases or a ruleset that already exists.

## 1. Preview

```bash
./init.sh --check
```

This changes nothing and exits 1 when a run would change something. Each `~` line is one pending change, written as `current -> wanted`.

If `init.sh` rejects `--check`, the repository has an older copy. Replace `init.sh` and `scripts/release.sh` with the files from `neg4n/good-typescript-library-template`, then start again.

## 2. Check each pending change against what the repository uses

| Pending change | It breaks something when | How to tell |
| --- | --- | --- |
| `has_wiki: true -> false` | the wiki has pages | `git ls-remote <repo-url>.wiki.git` succeeds |
| `has_projects: true -> false` | a project is linked to the repository | ask the user |
| `allow_squash_merge` or `allow_merge_commit` `-> false` | a pull request waits to auto-merge with that method | `gh pr list --json number,autoMergeRequest` |
| `Workflow token: write ... -> read ...` | a workflow has no `permissions:` block and writes to the repository | `grep -L 'permissions:' .github/workflows/*` |
| `Ruleset: missing -> created` | a person or job without admin rights pushes straight to `main` | read the workflows, ask the user |
| `package.json` | never: only `repository` and GitHub links change | none |

Show the user the pending changes and what you found. Wait for a yes when a row applies.

A `✗` line from `scripts/release.sh` means the release workflow is not the template's. Report it and leave it alone. Moving a repository to the template's release flow is a separate task.

## 3. Apply the GitHub side

```bash
./init.sh --skip-npm
```

This needs `gh` logged in as a repository admin. It needs no npm login and starts no release. Do not pass `--yes`: it pushes `package.json` straight to `main`.

If `package.json` changed, commit it on a branch and open a pull request.

## 4. Prove it

Run `./init.sh --check` again. It must report nothing pending on GitHub.

## 5. Hand the npm side to the user

The trusted publisher and 2FA-only publishing need an npm login with a browser 2FA prompt. Ask the user to run `./init.sh` in their own terminal. Never run `npm stage approve` or `npm stage reject` yourself.
