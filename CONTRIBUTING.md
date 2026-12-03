# Contributing

## Development Workflow

1. Enable pnpm with `corepack enable` (the version is pinned in `package.json`), then run `pnpm install` to install dependencies and set up Git hooks via Husky. The pre-commit hook runs `pnpm exec`, so npm alone is not enough
2. Create a feature branch from `main`
3. Make your changes
4. If the change affects users of the package, run `pnpm changeset` and commit the file it creates
5. Push and create a Pull Request
6. CI runs tests, linting, and type checking
7. After approval, rebase and merge to `main`

Maintainers release by merging the **Version Packages** PR and approving the
staged version on npm (`pnpm stage approve`). See "Releasing" in the README.

## Changesets

A changeset is a small Markdown file in `.changeset/` that says which bump a
change needs and what goes into the changelog:

```bash
pnpm changeset
```

- `patch` - Bug fix
- `minor` - New feature
- `major` - Breaking change

Docs, tests, CI and refactors that users do not notice need no changeset. One
PR can carry several changesets. Edit the generated file before you merge: its
text becomes the CHANGELOG entry.

Commit messages do not drive versions. Conventional commits are still welcome.

## Release scripts

`scripts/release.sh` is shared byte-for-byte with the monorepo template
[good-typescript-libraries-template](https://github.com/neg4n/good-typescript-libraries-template).
After you change it, run its tests (they use fake `gh` and `npm`, and reach no
network):

```bash
bash scripts/test/release.test.sh
```

## Husky setup

This project relies on Husky for Git hooks. Husky is installed as a dev dependency, so
the hooks have to be configured locally:

- `pnpm install` runs the `prepare` lifecycle script, which invokes
  Husky and writes the hooks into `.git/hooks`.
- The `prepare` script also runs automatically before `pnpm publish`, `pnpm pack`, and
  when installing the project from a Git URL. This ensures the hooks are present for
  contributors and before release builds are created.
- Unlike `postinstall`, `prepare` is skipped for consumers installing the published
  package from the npm registry. That keeps end users from needing Husky (or other dev
  tooling) in their production environments **across all package managers**.

## Code Quality

All code must pass:
- TypeScript type checking
- Ultracite linting (oxlint) and formatting (oxfmt)
- Test coverage requirements
- Pre-commit hooks

## Pull Request Guidelines

- Use descriptive titles and descriptions
- Keep changes focused and atomic
- Add a changeset when users of the package will notice the change
- Ensure all CI checks pass
- Request review from maintainers
- Rebase before merging to maintain linear history
