import type { Account, Snapshot } from '../types'
import type { Config } from './config'
import { type Io, sh } from './io'

/** accountsCmd runs again after this long. */
export const ACCOUNTS_MAX_AGE_MS = 60_000

export type AccountsState = { at: number | null; numbers: number[] }
export const newAccountsState = (): AccountsState => ({ at: null, numbers: [] })

/** `<N><TAB><config folder>` a line, as accountsCmd prints it: the numbers, ascending, each once. The folder is not used (see accountFromConfigDir). */
export function parseAccounts(out: string): number[] {
  const found = out.split('\n').flatMap(l => /^([1-9]\d*)\t/.exec(l)?.[1] ?? []).map(Number)
  return [...new Set(found)].sort((a, b) => a - b)
}

/** The weekly percent of a usage file; null when there is none, or when its window has ended (the value is old then). */
export function parseWeekPct(text: string | null, now: number): number | null {
  try {
    const w = JSON.parse(text ?? '')?.windows?.seven_day
    if (typeof w?.used_percentage !== 'number') return null
    return typeof w.resets_at === 'number' && w.resets_at * 1000 <= now ? null : w.used_percentage
  } catch {
    return null
  }
}

/**
 * The listed accounts and the `live` ones (those that live sessions name), by number, each with its week. How many are listed is the
 * length of what accountsCmd returns, never a number here; a failed run keeps the last list. The command runs once a minute; the
 * usage files are read at each refresh, so an account that has just come alive has its percent at once.
 */
export async function refreshAccounts(io: Io, c: Config, st: AccountsState, live: readonly number[] = []): Promise<Account[]> {
  const now = await io.now()
  if (c.accountsCmd !== '' && (st.at === null || now - st.at >= ACCOUNTS_MAX_AGE_MS)) {
    st.at = now
    const r = await io.run(sh(c.accountsCmd), 10_000)
    const numbers = r.exitCode === 0 ? parseAccounts(r.stdout) : []
    if (numbers.length > 0) st.numbers = numbers
  }
  const all = [...new Set([...st.numbers, ...live])].sort((a, b) => a - b)
  return Promise.all(all.map(async n => (
    { n, weekPct: c.usageFile === '' ? null : parseWeekPct(await io.read(c.usageFile.replaceAll('{n}', String(n))), now) }
  )))
}

/** What the display shows: each listed account, and each one that a live session names, by number, with its live sessions. */
export function accountsOf(snap: Pick<Snapshot, 'accounts' | 'sessions'>): (Account & { live: number })[] {
  const week = new Map(snap.accounts.map(a => [a.n, a.weekPct]))
  const numbers = [...new Set([...week.keys(), ...snap.sessions.map(s => s.account)])].sort((a, b) => a - b)
  return numbers.map(n => ({ n, weekPct: week.get(n) ?? null, live: snap.sessions.filter(s => s.account === n).length }))
}
