---
name: init-metadata
description: Writes the metadata people find a library by, which is the GitHub description, topics and homepage plus the package.json description and keywords, in the style of the owner's other libraries. Use when setting up a new library from this template, or when asked to add topics or tags, keywords or a description, or to make a package easier to find on GitHub or npm.
---

# Library metadata for discovery

GitHub search, GitHub topic pages and npm search all match on the name, the description, and the topics or keywords. npm search also reads the README. `init.sh` already owns `name`, `repository` and `bugs` in package.json, so leave those alone.

## 1. Read

- The library: README, `package.json`, the exports of `src/index.ts`. Learn what it does, who needs it, and which host it plugs into (remark, ESLint, Vite, Next.js, none).
- The current values:
  ```bash
  gh repo view --json description,repositoryTopics,homepageUrl
  jq '{description, keywords, homepage, funding}' package.json
  ```
- The owner's style, from their other libraries:
  ```bash
  gh repo list "$(gh repo view --json owner --jq .owner.login)" --limit 200 --source --no-archived --visibility public \
    --json name,description,repositoryTopics,homepageUrl,stargazerCount,pushedAt,templateRepository
  ```
  Use the repositories whose `templateRepository.name` starts with `good-typescript-librar`. With fewer than three, add the owner's most starred libraries. Newer repositories count more than older ones. Note the length of the descriptions, how they open, emoji or none, a final period or none, how many topics, and where the homepage points.

## 2. Choose

**Description.** One sentence that says what the library does and for what, in the words a person types into search. Name the host by its real name (`remark`, not "Markdown tooling"). Follow the owner's style for tone and punctuation. GitHub allows 350 characters. Use the same sentence on GitHub and in package.json.

**Topics and keywords.** Use one list of 6 to 12 terms for both. GitHub topics take lowercase letters, digits and hyphens, at most 50 characters each and 20 per repository, so spell keywords the same way.

1. The keyword the host's own plugin lists read, when there is a host: `remark-plugin`, `rollup-plugin`, `vite-plugin`, `eslint-plugin`, `babel-plugin`, `postcss-plugin`. To find it, read the keywords of the host's most used plugins: `npm view <plugin> keywords`.
2. The host and its family (`remark`, `unified`, `markdown`).
3. What the library handles, in the nouns and synonyms people search for (`bitflags`, `bitmask`, `bitset`).
4. A runtime only when it is the point (`cloudflare-workers`, `bun`).
5. `typescript`.

Measure every candidate and drop the ones nobody uses, unless the term is the library's own:

```bash
gh api "search/repositories?q=topic:NAME&per_page=1" --jq .total_count
curl -s "https://registry.npmjs.org/-/v1/search?text=keywords:NAME&size=1" | jq .total
```

Remove what the template left behind (`library`, `template`).

**Homepage.** The documentation site when there is one. Otherwise do what the owner's other libraries do. Keep a package.json `homepage` that is not on github.com.

**Funding.** Copy `funding` from the owner's other libraries when they have it. Do not invent one.

## 3. Propose, then apply

Show one table with the current and the proposed value of each field, with the numbers behind each topic. Apply after the user agrees.

```bash
gh repo edit --description "..." --homepage "https://..." --add-topic a,b --remove-topic c
```

Edit `description` and `keywords` in package.json, commit on a branch and open a pull request. npm shows them from the next release. Add a patch changeset (`pnpm changeset`) when they should ship now.

Tell the user about the social preview image (Settings > General > Social preview, 1280 by 640 pixels). No API sets it.
