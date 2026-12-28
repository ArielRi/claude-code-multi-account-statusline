export type Limit = { kind: string; percentUsed: number; resetsAt?: string }

/** The figures drawn, and when they were drawn from (`now`). */
export type Snapshot = {
  now: number
  startedAt: number
  /** "work" for a config dir named .claude-work; empty for the default one. */
  account: string
  contextPercent: number | null
  limits: Limit[]
  usd: number | null
}

declare module 'claude-code' {
  interface PluginState {
    'usage-band': { snapshot: Snapshot | null; isHidden: boolean }
  }
}
