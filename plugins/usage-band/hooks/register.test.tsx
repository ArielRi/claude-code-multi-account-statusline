import { expect, mock, test } from 'claude-code/testing'
import type { On } from 'claude-code'

const NOW = Date.UTC(2026, 11, 15, 12)
const HOUR = 3600e3
const BAND = {
  plugin: 'usage-band',
  component: 'AbovePrompt',
  requestId: 'usage-band',
  props: { hasSurvey: false, isCollapsed: false, isWorking: false, maxRows: 10, bodyColumns: 100, scroll: { offset: 0, bodyRows: 10 }, view: {} },
} as const

const at = (ms: number) => new Date(NOW + ms).toISOString()
const USAGE = {
  startedAt: NOW - 1.5 * HOUR,
  context: { window: 200000, tokens: 50000, percent: 25 },
  rateLimits: [
    { kind: 'five_hour', percentUsed: 30.4, resetsAt: at(2.5 * HOUR) },
    { kind: 'seven_day', percentUsed: 80, resetsAt: at(84 * HOUR) },
  ],
  cost: { usd: 1.234 },
}

function world(on: On, usage: object, stored = {}) {
  mock.clock(on, { now: NOW })
  mock.store(on, stored)
  on('command.register', () => ({ value: { command: 'usage-band' } }))
  on('session.usage', () => ({ value: usage }) as never)
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('ui.render', ($, e) => {
    const { Text } = $.ui.resolve(e)
    return <Text>engine</Text>
  })
}
const START = { cwd: '/', surface: 'desktop', isInteractive: true } as const

test('draws context, limits with pace, session time and cost', async ($, on) => {
  world(on, USAGE)
  await $.session.start(START)
  for (const surface of ['desktop', 'vscode', 'mobile'] as const) {
    const ui = await $.ui.mount({ ...BAND, surface })
    for (const text of [/^25%$/, /^30%$/, /^resets in 2h30m$/, /^80%$/, /resets in 3d12h · over pace/, /Session 1h30m · ~\$1\.23 at API prices/]) {
      expect(await ui.find({ type: 'Text', text })).toBeDefined()
    }
    await ui.unmount()
  }
})

test('leaves the terminal to ccstatusline', async ($, on) => {
  world(on, USAGE)
  await $.session.start(START)
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect(await ui.find({ type: 'Text', text: /engine/ })).toBeDefined()
  await ui.unmount()
})

test('a new session shows the last known limits, minus those that reset', async ($, on) => {
  const limits = [
    { kind: 'five_hour', percentUsed: 66, resetsAt: at(-HOUR) },
    { kind: 'seven_day', percentUsed: 12, resetsAt: at(84 * HOUR) },
  ]
  world(on, { startedAt: NOW, context: { window: 200000 }, rateLimits: [] }, { limits })
  await $.session.start(START)
  const ui = await $.ui.mount({ ...BAND, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: /^12%$/ })).toBeDefined()
  expect(await ui.find({ type: 'Text', text: /66/ })).toBeUndefined()
  await ui.unmount()
})

test('/usage-band hides and shows it', async ($, on) => {
  world(on, USAGE)
  await $.session.start(START)
  const run = () => $.command.run({ command: 'usage-band', args: '' } as never)
  await run()
  let ui = await $.ui.mount({ ...BAND, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: /engine/ })).toBeDefined()
  await ui.unmount()
  await run()
  ui = await $.ui.mount({ ...BAND, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: /^25%$/ })).toBeDefined()
  await ui.unmount()
})
