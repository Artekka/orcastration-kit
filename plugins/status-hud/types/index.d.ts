export type Busy = 'busy' | 'idle' | 'shell'

/** One session's self-report, written to <statusDir>/sessions/<id>.json. */
export type Heartbeat = {
  id: string
  name: string
  model: string
  /** The account's number, from CLAUDE_CONFIG_DIR (none = 1). */
  account: number
  tokens: number
  window: number
  state: Busy
  activity: string
  at: number
}

/** The shared host reading, written to <statusDir>/host.json by whichever session finds it stale. */
export type Host = {
  at: number
  threads: number
  load: [number, number, number]
  ramUsedGb: number
  ramTotalGb: number
  disks: { mount: string; usedGb: number; totalGb: number }[]
  gpu: { util: number; vramUsedGb: number; vramTotalGb: number; tempC: number } | null
  commit: { usedPct: number; limitGb: number; usedGb: number; at: number } | null
  hist: { load: number[]; ram: number[]; gpu: number[] }
}

/** One account that accountsCmd lists or a live session names. */
export type Account = {
  n: number
  /** Percent of the weekly limit in use; null = no reading. */
  weekPct: number | null
}

export type Snapshot = {
  now: number
  selfId: string
  sessions: Heartbeat[]
  host: Host | null
  /** null = no quiet mode configured. */
  quietMode: boolean | null
  /** False = the toggle's script is missing where this session runs, so the chip is hidden (undefined counts as available). */
  quietAvail?: boolean
  /** The last failed press, shown as a red chip until `until` (epoch ms). */
  quietErr?: QuietErr | null
  /** The listed accounts and those of the live sessions, by number; empty in a session that draws nothing. */
  accounts: Account[]
}

export type QuietErr = { wanted: boolean; msg: string; until: number }

declare module 'claude-code' {
  interface PluginState {
    'status-hud': {
      snap: Snapshot | null
      /** session id -> epoch ms until which it flashes red. */
      flash: Record<string, number>
      /** Highlighted session index in the pane. */
      sel: number
      /** Runtime variant override from /hud (config is the default). */
      variant: string | null
    }
  }
}
