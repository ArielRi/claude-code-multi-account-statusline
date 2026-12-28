import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { Limit, Snapshot } from '../types'
import { formatTime, levelOf, paceOf } from './pace'
import type { Pace } from './pace'

const snapshot = atom({ plugin: 'usage-band', key: 'snapshot' } as const, null)
const isHidden = atom({ plugin: 'usage-band', key: 'isHidden' } as const, false)

const LABELS: Record<string, string> = { five_hour: '5h', seven_day: '7d', spend_limit: 'Spend' }
const COLORS = { ok: 'success', near: 'warning', over: 'error' } as const

const ICONS = { ok: '🟢', near: '🟡', over: '🔴' } as const

/** The windows still running, with their pace and countdown. */
function currentLimits(data: Snapshot) {
  return data.limits.flatMap(limit => {
    const left = limit.resetsAt === undefined ? NaN : Date.parse(limit.resetsAt) - data.now
    if (left <= 0) return []

    return [
      {
        label: LABELS[limit.kind] ?? limit.kind,
        percent: limit.percentUsed,
        pace: paceOf(limit.kind, limit.percentUsed, left),
        time: formatTime(left),
      },
    ]
  })
}

function sessionText(data: Snapshot): string {
  const time = `Session ${formatTime(data.now - data.startedAt) || '0m'}`

  return data.usd ? `${time} · ~$${data.usd.toFixed(2)} at API prices` : time
}

function usageText(data: Snapshot): string {
  const parts = currentLimits(data).map(
    ({ label, percent, pace, time }) =>
      `${ICONS[pace]} ${label} ${Math.round(percent)}%${time && ` (resets in ${time})`}`,
  )
  if (data.contextPercent !== null) {
    parts.unshift(`${ICONS[levelOf(data.contextPercent)]} Context ${data.contextPercent}%`)
  }

  if (parts.length > 0 && data.account !== '') parts.unshift(data.account)

  return parts.join(' · ')
}

async function refresh($: EngineInterface): Promise<Snapshot> {
  // "summary" is estimated locally: it sends no request.
  const [usage, now, configDir] = await Promise.all([
    $.session.usage({ breakdown: 'summary' }),
    $.clock.now(),
    $.env.get('CLAUDE_CONFIG_DIR'),
  ])
  // Measured as the app's own meter does, against the window that triggers
  // compaction. It can be far smaller than the model's (400k of 1M).
  const { tokens, percent, breakdown } = usage.context
  const contextPercent =
    tokens !== undefined && breakdown
      ? Math.round((tokens / breakdown.rawMaxTokens) * 100)
      : (percent ?? null)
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
    account: /[\\/]\.claude-([A-Za-z0-9_-]+)[\\/]?$/.exec(configDir ?? '')?.[1] ?? '',
    contextPercent,
    limits,
    usd: usage.cost?.usd ?? null,
  }
  await update($, snapshot, () => next)

  return next
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    await $.command.register({
      name: 'usage-band',
      description: 'Show usage now; "hide" or "show" turns the automatic display off or on',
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

  // Remote Control and other headless sessions have no surface to draw on:
  // there the figures go under each answer, as a notice the model never reads.
  on('turn.complete', async ($, e, next) => {
    const answer = await next(e)
    if (e.agentId !== undefined || (await read($, isHidden))) return answer
    if ((await $.session.surfaces()).length > 0) return answer
    const text = usageText(await refresh($))

    return text === '' ? answer : { ...answer, text }
  })

  on('command.run', { command: 'usage-band' }, async ($, e) => {
    const arg = e.args.trim()
    if (arg === 'hide' || arg === 'show') {
      const hide = arg === 'hide'
      await update($, isHidden, () => hide)
      await $.store.set('isHidden', hide)

      return { text: hide ? 'Automatic usage display off.' : 'Automatic usage display on.' }
    }
    const data = await refresh($)

    return { text: [usageText(data), sessionText(data)].filter(Boolean).join(' · ') }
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

    const limits = currentLimits(data).map(({ label, percent, pace, time }) => {
      const notes = [time && `resets in ${time}`, pace === 'over' && 'over pace'].filter(Boolean)

      return meter(label, percent, pace, notes.join(' · '))
    })

    return (
      <Box columnGap="lg" rowGap="xs" flexWrap="wrap" alignItems="center">
        {data.account !== '' && <Text bold>{data.account}</Text>}
        {data.contextPercent !== null &&
          meter('Context', data.contextPercent, levelOf(data.contextPercent), '')}
        {limits}
        <Text dimColor>{sessionText(data)}</Text>
      </Box>
    )
  })
}
