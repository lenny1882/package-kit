// Run by `claude plugin test plugin`, which test/run-tests.sh does. The test's
// own tool.call hook stands for the engine beneath the mod.
import { expect, test } from 'claude-code/testing'

test('rm -rf / is refused', async ($, on) => {
  on('tool.call', () => ({ result: { text: 'ran' } }))
  const r = await $.tool.call({ tool: 'Bash', command: 'rm -rf /' })
  expect(r.deny).toContain('refusing')
})

test('any other command runs', async ($, on) => {
  on('tool.call', () => ({ result: { text: 'ran' } }))
  const r = await $.tool.call({ tool: 'Bash', command: 'ls' })
  expect(r.deny).toBeUndefined()
})
