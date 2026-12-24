// Conformance scenarios (lienzo/conformance/scenarios): every step that does not need the link-preview stack must
// produce the output recorded in the golden.
import { afterAll, beforeAll, describe, expect, it } from 'vitest'
import { loadSqlite } from '../../src/core/database'
import type { ScenarioOutcome } from './scenarios'
import { describeOutcome, runScenario } from './scenarios'
import { fixtures } from './support'

const outcomes: ScenarioOutcome[] = []

describe('conformance scenarios', () => {
  beforeAll(async () => {
    await loadSqlite()
  })

  const names = fixtures('scenarios')

  it('finds the corpus', () => {
    expect(names.length).toBeGreaterThan(0)
  })

  for (const name of names) {
    it(name, () => {
      const outcome = runScenario(name)
      outcomes.push(outcome)
      if (outcome.failures.length > 0) {
        const shown = outcome.failures.slice(0, 40)
        const more = outcome.failures.length > shown.length ? `\n… ${outcome.failures.length - shown.length} more difference(s)` : ''
        expect.fail(`${describeOutcome(outcome)}\n${shown.join('\n')}${more}`)
      }
    })
  }

  afterAll(() => {
    const steps = outcomes.reduce((n, o) => n + o.total, 0)
    const verified = outcomes.reduce((n, o) => n + o.verified, 0)
    const lines = outcomes.map(describeOutcome)
    console.log(`Conformance scenarios: ${verified}/${steps} steps verified\n` + lines.join('\n'))
  })
})
