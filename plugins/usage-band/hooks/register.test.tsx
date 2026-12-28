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
  // 25% of the model's window, 63% of the one that triggers compaction.
  context: { window: 1000000, tokens: 250000, percent: 25, breakdown: { rawMaxTokens: 400000 } },
  rateLimits: [
    { kind: 'five_hour', percentUsed: 30.4, resetsAt: at(2.5 * HOUR) },
    { kind: 'seven_day', percentUsed: 80, resetsAt: at(84 * HOUR) },
  ],
  cost: { usd: 1.234 },
}

function world(on: On, usage: object, stored = {}, surfaces: string[] = []) {
  mock.clock(on, { now: NOW })
  mock.store(on, stored)
  mock.env(on, { CLAUDE_CONFIG_DIR: '/home/me/.claude-work' })
  on('command.register', () => ({ value: { command: 'usage-band' } }))
  on('session.usage', () => ({ value: usage }) as never)
  on('session.surfaces', () => ({ value: surfaces }) as never)
  on('turn.complete', () => ({ text: 'the answer' }) as never)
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
    for (const text of [/^work$/, /^63%$/, /^30%$/, /^resets in 2h30m$/, /^80%$/, /resets in 3d12h · over pace/, /Session 1h30m · ~\$1\.23 at API prices/]) {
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

const LINE = 'work · 🟢 Context 63% · 🟢 5h 30% (resets in 2h30m) · 🔴 7d 80% (resets in 3d12h)'

test('/usage-band prints the figures; hide and show turn the band off and on', async ($, on) => {
  world(on, USAGE)
  await $.session.start(START)
  const run = (args: string) => $.command.run({ command: 'usage-band', args } as never)
  expect((await run('')).text).toBe(`${LINE} · Session 1h30m · ~$1.23 at API prices`)
  await run('hide')
  let ui = await $.ui.mount({ ...BAND, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: /engine/ })).toBeDefined()
  await ui.unmount()
  await run('show')
  ui = await $.ui.mount({ ...BAND, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: /^63%$/ })).toBeDefined()
  await ui.unmount()
})

const TURN = { answer: 'the answer', reason: 'answer' }

test('with no surface, the figures go under each main answer until hidden', async ($, on) => {
  world(on, USAGE)
  await $.session.start({ ...START, surface: null })
  expect((await $.turn.complete(TURN as never)).text).toBe(LINE)
  expect((await $.turn.complete({ ...TURN, agentId: 'a1' } as never)).text).toBe('the answer')
  await $.command.run({ command: 'usage-band', args: 'hide' } as never)
  expect((await $.turn.complete(TURN as never)).text).toBe('the answer')
})

test('where the band or ccstatusline draws, answers stay as they are', async ($, on) => {
  world(on, USAGE, {}, ['desktop'])
  await $.session.start(START)
  expect((await $.turn.complete(TURN as never)).text).toBe('the answer')
})
