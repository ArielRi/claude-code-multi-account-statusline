import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { Limit, Snapshot } from '../types'
import { formatTime, levelOf, paceOf } from './pace'
import type { Pace } from './pace'

const snapshot = atom({ plugin: 'usage-band', key: 'snapshot' } as const, null)
const isHidden = atom({ plugin: 'usage-band', key: 'isHidden' } as const, false)

const LABELS: Record<string, string> = { five_hour: '5h', seven_day: '7d', spend_limit: 'Spend' }
const COLORS = { ok: 'success', near: 'warning', over: 'error' } as const

async function refresh($: EngineInterface) {
  const [usage, now] = await Promise.all([$.session.usage(), $.clock.now()])
  let limits: Limit[] = usage.rateLimits
  if (limits.length > 0) {
    await $.store.set('limits', limits)
  } else {
    // A new session has no reading until its first response: show the last one
    // any session had. Windows that have reset since are dropped when drawn.
    limits = ((await $.store.get('limits')) as Limit[] | undefined) ?? []
  }
  const next: Snapshot = {
    now,
    startedAt: usage.startedAt,
    contextPercent: usage.context.percent ?? null,
    limits,
    usd: usage.cost?.usd ?? null,
  }
  await update($, snapshot, () => next)
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    await $.command.register({
      name: 'usage-band',
      description: 'Show or hide the usage band above the prompt',
    })
    const wasHidden = (await $.store.get('isHidden')) === true
    await update($, isHidden, () => wasHidden)
    await refresh($)
    // Keeps the countdowns moving while nothing else happens.
    $.clock.every(60_000, () => refresh($))

    return next(e)
  })

  on('session.measure', async ($, e, next) => {
    await refresh($)

    return next(e)
  })

  on('command.run', { command: 'usage-band' }, async $ => {
    const hide = !(await read($, isHidden))
    await update($, isHidden, () => hide)
    await $.store.set('isHidden', hide)

    return { text: hide ? 'Usage band hidden.' : 'Usage band shown.' }
  })

  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    // The terminal has ccstatusline for this.
    if (e.surface === 'terminal' || e.props.hasSurvey) return next(e)
    const data = await read($, snapshot)
    if (data === null || (await read($, isHidden))) return next(e)

    const { Box, Text } = $.ui.resolve(e)

    const meter = (label: string, percent: number, pace: Pace, note: string) => (
      <Box key={label} gap="sm" alignItems="center">
        <Text dimColor>{label}</Text>
        <Box width={8} height={0.3} backgroundColor="promptBorder">
          <Box
            width={`${Math.max(0, Math.min(100, Math.round(percent)))}%`}
            height={0.3}
            backgroundColor={COLORS[pace]}
          />
        </Box>
        <Text color={pace === 'ok' ? undefined : COLORS[pace]}>{Math.round(percent)}%</Text>
        {note !== '' && <Text dimColor>{note}</Text>}
      </Box>
    )

    const limits = data.limits.flatMap(limit => {
      const left = limit.resetsAt === undefined ? NaN : Date.parse(limit.resetsAt) - data.now
      if (left <= 0) return []
      const pace = paceOf(limit.kind, limit.percentUsed, left)
      const time = formatTime(left)
      const notes = [time && `resets in ${time}`, pace === 'over' && 'over pace'].filter(Boolean)

      return [meter(LABELS[limit.kind] ?? limit.kind, limit.percentUsed, pace, notes.join(' · '))]
    })
    const session = [
      formatTime(data.now - data.startedAt) || '0m',
      data.usd !== null && data.usd > 0 && `~$${data.usd.toFixed(2)} at API prices`,
    ].filter(Boolean)

    return (
      <Box columnGap="lg" rowGap="xs" flexWrap="wrap" alignItems="center">
        {data.contextPercent !== null &&
          meter('Context', data.contextPercent, levelOf(data.contextPercent), '')}
        {limits}
        <Text dimColor>Session {session.join(' · ')}</Text>
      </Box>
    )
  })
}
