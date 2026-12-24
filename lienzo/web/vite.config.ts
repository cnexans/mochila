import { defineConfig } from 'vitest/config'
import preact from '@preact/preset-vite'

// The app is a static bundle: it can be served from any path (base './') and works offline once loaded.
export default defineConfig({
  base: './',
  plugins: [preact()],
  optimizeDeps: { exclude: ['@sqlite.org/sqlite-wasm'] },
  build: { target: 'es2022' },
  test: { include: ['tests/**/*.test.ts'], environment: 'node', testTimeout: 60_000 },
})
