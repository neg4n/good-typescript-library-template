# Changesets

Add a changeset to every PR that changes what users of the package get:

```sh
pnpm changeset
```

Pick the bump (patch, minor or major) and write one or two sentences for the
changelog. Commit the generated `.changeset/*.md` file with your change.

After the merge, CI opens or updates the **Version Packages** PR. Merging that
PR stages the release on npm. A maintainer approves it with `pnpm stage approve`.

Docs: https://changesets.dev
