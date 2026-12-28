// The same burn-rate rule as ccs.js, which test/pace.test.js holds it to.
export type Pace = 'ok' | 'near' | 'over'

const WINDOW_MS: Record<string, number> = {
  five_hour: 5 * 3600e3,
  seven_day: 7 * 86400e3,
}

/** Usage against what an even pace would have used by now; plain levels where the window's length is unknown. */
export function paceOf(kind: string, percent: number, msLeft: number): Pace {
  const windowMs = WINDOW_MS[kind]
  if (windowMs === undefined) return levelOf(percent)
  const elapsed = msLeft > 0 ? Math.max(0, windowMs - msLeft) / windowMs : 1
  const expected = Math.max(5, elapsed * 100)
  if (percent >= 90 || percent > expected) return 'over'
  return percent > expected * 0.9 ? 'near' : 'ok'
}

export function levelOf(percent: number): Pace {
  if (percent >= 90) return 'over'
  return percent >= 70 ? 'near' : 'ok'
}

export function formatTime(ms: number): string {
  if (!Number.isFinite(ms) || ms <= 0) return ''
  const total = Math.round(ms / 60000)
  const d = Math.floor(total / 1440)
  const h = Math.floor((total % 1440) / 60)
  const m = total % 60
  if (d > 0) return `${d}d${h}h`
  return h > 0 ? `${h}h${m}m` : `${m}m`
}
