import { defineConfig } from 'oxfmt'
import ultracite from 'ultracite/oxfmt'

export default defineConfig({
  ...ultracite,
  arrowParens: 'avoid',
  ignorePatterns: [...ultracite.ignorePatterns, '**/*.md', '**/*.{yml,yaml}', '**/*.json5'],
  jsxSingleQuote: true,
  printWidth: 100,
  semi: false,
  singleQuote: true,
  sortImports: { ...ultracite.sortImports, newlinesBetween: false },
  sortPackageJson: false,
  trailingComma: 'es5',
})
