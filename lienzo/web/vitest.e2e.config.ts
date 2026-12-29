import { defineConfig } from 'vitest/config'

// End-to-end tests: a real Chromium (Playwright) against the Vite dev server. Run with `npm run e2e`.
export default defineConfig({
  test: {
    include: ['e2e/**/*.e2e.ts'],
    testTimeout: 60_000,
    hookTimeout: 120_000,
    fileParallelism: false,
  },
})
