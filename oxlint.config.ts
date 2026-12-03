import { defineConfig } from 'oxlint'
import core from 'ultracite/oxlint/core'
import vitest from 'ultracite/oxlint/vitest'

export default defineConfig({
  env: core.env,
  extends: [core, vitest],
  ignorePatterns: core.ignorePatterns,
  rules: {
    'no-undef': 'error',
    // oxfmt sortImports orders whole import lines, not the names inside braces.
    'sort-imports': ['error', { ignoreCase: true, ignoreDeclarationSort: true }],
    // Overrides Ultracite's func-style: expression.
    'func-style': ['error', 'declaration', { allowArrowFunctions: true }],
  },
})
