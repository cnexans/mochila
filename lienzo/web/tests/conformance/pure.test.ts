// Runs every `lienzo/conformance/pure/*.json` against its golden, one test per case (`<file> #<index> <fn>`).
import { describe, expect, test } from 'vitest'
import { corpusPath, fixtures } from './support'
import { PURE_SKIPS, pureCases, runPureFile } from './pure'

const files = fixtures('pure')

test('the pure corpus is present', () => {
  expect(files.length).toBeGreaterThan(0)
})

for (const name of files) {
  describe(`pure/${name}`, () => {
    const file = corpusPath('pure', name)
    const cases = pureCases(file) ?? []
    // Run once per file, lazily, so a crash is reported by the tests and not at collection time.
    let results: ReturnType<typeof runPureFile> | null = null
    const result = (index: number) => {
      results ??= runPureFile(file)
      return results[index]
    }

    cases.forEach(({ fn, input }, index) => {
      const title = `#${index} ${fn}`
      const reason = PURE_SKIPS.get(fn)
      if (reason !== undefined) {
        test.skip(`${title} (skipped: ${reason})`, () => {})
        return
      }
      test(title, () => {
        const r = result(index)
        if (r.failures.length > 0) {
          throw new Error(`${fn} does not conform\n  in: ${JSON.stringify(input)}\n  ${r.failures.join('\n  ')}`)
        }
      })
    })

    test('case count matches the golden', () => {
      const extra = (results ??= runPureFile(file)).slice(cases.length)
      expect(extra.flatMap((r) => r.failures)).toEqual([])
    })
  })
}
