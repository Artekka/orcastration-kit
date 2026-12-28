import { expect, test } from 'claude-code/testing'

import { accountsOf, newAccountsState, parseAccounts, parseWeekPct, refreshAccounts, ACCOUNTS_MAX_AGE_MS } from '../lib/accounts'
import { parseConfig } from '../lib/config'
import { parseHeartbeat } from '../lib/heartbeat'
import { drawBand, drawCompact, drawPane, lineText, type View } from '../lib/layout'
import type { Account, Heartbeat, Snapshot } from '../types'
import { fakeIo } from './fakeio'

const LIST = '1\t/h/.claude\n2\t/h/.claude-acct2\n3\t/h/.claude-acct3\n'
const usage = (pct: number, resets: number | null = 2_000): string => JSON.stringify({ windows: { five_hour: null, seven_day: { used_percentage: pct, resets_at: resets } } })
const cfg = parseConfig({ accountsCmd: 'python3 accounts.py list', usageFile: '~/u/account-{n}.json' }, '/h')
const S = (name: string, account: number): Heartbeat => ({ id: name, name, model: 'opus', account, tokens: 100_000, window: 1_000_000, state: 'busy', activity: 'x', at: 0 })
const A = (n: number, weekPct: number | null = null): Account => ({ n, weekPct })
const view = (accounts: Account[], sessions: Heartbeat[]): View => {
  const snap: Snapshot = { now: 1_000, selfId: 'Orca', sessions, host: null, quietMode: null, accounts }
  return { snap, cfg, flash: {}, sel: 0, now: 1_000 }
}
const head = (v: View, cols = 200): string => lineText(drawBand(v, cols, 10)[0]!)

test('a heartbeat keeps any positive whole account number; anything else is account 1', async () => {
  const acct = (v: unknown): number | undefined => parseHeartbeat(JSON.stringify({ id: 'a', name: 'n', at: 5, account: v }))?.account
  for (const n of [1, 2, 3, 9, 12]) expect(acct(n)).toBe(n)
  for (const v of [0, -1, 2.5, '3', null, undefined]) expect(acct(v)).toBe(1)
})

test('the list: one account for each line "<N><TAB><folder>", ascending; foreign lines are skipped', async () => {
  expect(parseAccounts(LIST)).toEqual([1, 2, 3])
  expect(parseAccounts('10\t/a\n2\t/b\n2\t/b\nwarning: x\n0\t/c\n3 /d\n')).toEqual([2, 10])
  expect(parseAccounts('')).toEqual([])
})

test('the week: the percent of a running window; an ended one, a torn file and no file give nothing', async () => {
  expect(parseWeekPct(usage(59), 1_999_000)).toBe(59)
  expect(parseWeekPct(usage(0), 1_999_000)).toBe(0)
  expect(parseWeekPct(usage(59, null), 1_999_000)).toBe(59)
  expect(parseWeekPct(usage(59), 2_000_000)).toBe(null)
  for (const t of [null, '{"win', '[]', '{"windows":{"seven_day":null}}', '{"windows":{"seven_day":{"used_percentage":"9"}}}']) expect(parseWeekPct(t, 0)).toBe(null)
})

test('refresh: the command says which accounts there are; it runs once a minute, and a failure keeps the last list', async () => {
  let answer = { exitCode: 0, stdout: LIST }
  const f = fakeIo({ now: 1_000_000, runs: () => answer })
  f.files.set('/h/u/account-2.json', { text: usage(70, 9_999), mtimeMs: 0 })
  const st = newAccountsState()
  expect(await refreshAccounts(f.io, cfg, st)).toEqual([A(1), A(2, 70), A(3)])
  expect(f.calls).toEqual([['sh', '-c', 'python3 accounts.py list']])
  await refreshAccounts(f.io, cfg, st)
  expect(f.calls.length).toBe(1)
  answer = { exitCode: 1, stdout: '' }
  f.setNow(1_000_000 + ACCOUNTS_MAX_AGE_MS)
  expect((await refreshAccounts(f.io, cfg, st)).map(a => a.n)).toEqual([1, 2, 3])
  expect(f.calls.length).toBe(2)
  await refreshAccounts(f.io, cfg, st)
  expect(f.calls.length).toBe(2)
  answer = { exitCode: 0, stdout: `${LIST}4\t/h/.claude-acct4\n` }
  f.setNow(1_000_000 + 2 * ACCOUNTS_MAX_AGE_MS)
  expect((await refreshAccounts(f.io, cfg, st)).map(a => a.n)).toEqual([1, 2, 3, 4])
})

test('with no command and no usage file nothing is run or read', async () => {
  const f = fakeIo({})
  expect(await refreshAccounts(f.io, parseConfig({}, '/h'), newAccountsState())).toEqual([])
  expect(f.calls).toEqual([])
})

test('refresh: a failed run that printed a part of the list keeps the last list whole', async () => {
  let answer = { exitCode: 0, stdout: LIST }
  const f = fakeIo({ now: 1_000_000, runs: () => answer })
  const st = newAccountsState()
  await refreshAccounts(f.io, cfg, st)
  answer = { exitCode: 1, stdout: '1\t/h/.claude\n' }
  f.setNow(1_000_000 + 60_000)
  expect((await refreshAccounts(f.io, cfg, st)).map(a => a.n)).toEqual([1, 2, 3])
  expect(f.calls.length).toBe(2)
})

test('refresh: the command waits a full minute, in figures', async () => {
  const f = fakeIo({ now: 1_000_000, runs: () => ({ exitCode: 0, stdout: LIST }) })
  const st = newAccountsState()
  await refreshAccounts(f.io, cfg, st)
  f.setNow(1_000_000 + 59_999)
  await refreshAccounts(f.io, cfg, st)
  expect(f.calls.length).toBe(1)
  f.setNow(1_000_000 + 60_000)
  await refreshAccounts(f.io, cfg, st)
  expect(f.calls.length).toBe(2)
})

test('refresh: an account outside the list has its percent as soon as a live session names it, with no new run of the command', async () => {
  const f = fakeIo({ now: 1_000_000, runs: () => ({ exitCode: 0, stdout: '1\t/h/.claude\n2\t/h/.claude-acct2\n' }) })
  f.files.set('/h/u/account-5.json', { text: usage(55, 9_999), mtimeMs: 0 })
  const st = newAccountsState()
  expect(await refreshAccounts(f.io, cfg, st, [1])).toEqual([A(1), A(2)])
  f.setNow(1_003_000)
  expect(await refreshAccounts(f.io, cfg, st, [5, 1, 5])).toEqual([A(1), A(2), A(5, 55)])
  expect(f.calls.length).toBe(1)
  expect(await refreshAccounts(f.io, cfg, st, [1])).toEqual([A(1), A(2)])
})

test('refresh: a usage file with no command still gives each live account its percent', async () => {
  const f = fakeIo({ now: 1_000_000 })
  for (const n of [1, 2]) f.files.set(`/h/u/account-${n}.json`, { text: usage(10 * n, 9_999), mtimeMs: 0 })
  const only = parseConfig({ usageFile: '~/u/account-{n}.json' }, '/h')
  expect(await refreshAccounts(f.io, only, newAccountsState(), [2, 1])).toEqual([A(1, 10), A(2, 20)])
  expect(f.calls).toEqual([])
})

test('what is shown is in order by number, whatever order the list and the sessions come in', async () => {
  const v = view([A(3), A(1)], [S('a', 12), S('b', 2)])
  expect(accountsOf(v.snap).map(a => a.n)).toEqual([1, 2, 3, 12])
  expect(head(v)).toMatch(/acct 1 .*acct 2 .*acct 3 .*acct 12 /)
})

test('what is shown: every listed account and every account that a live session names', async () => {
  expect(accountsOf(view([A(1, 59), A(2), A(3)], [S('a', 2), S('b', 5), S('c', 2)]).snap)).toEqual([
    { n: 1, weekPct: 59, live: 0 }, { n: 2, weekPct: null, live: 2 }, { n: 3, weekPct: null, live: 0 }, { n: 5, weekPct: null, live: 1 },
  ])
})

test('band: the header has one block for each account found, one with no live session too', async () => {
  const ss = [S('a', 1), S('b', 1), S('c', 3)]
  expect(head(view([A(1, 59)], ss.slice(0, 2)))).toContain('SESSIONS 2 · acct 1 ×2 59% ')
  expect(head(view([A(1, 59), A(2, 70), A(3)], ss))).toContain('SESSIONS 3 · acct 1 ×2 59% · acct 2 ×0 70% · acct 3 ×1 ')
  expect(head(view([1, 2, 3, 4].map(n => A(n, 5)), ss))).toContain('· acct 4 ×0 5% ')
  expect(head(view([], []))).toContain(' SESSIONS 0 ')
})

test('band: with too little room the blocks get short, then the last ones fold into "+N accts"; the tag stays whole', async () => {
  const many = (k: number): Account[] => Array.from({ length: k }, (_, i) => A(i + 1, 50))
  const ss = [S('a', 1)]
  expect(head(view(many(6), ss), 160)).toContain('· 1×1 50% · 2×0 50% ')
  const folded = head(view(many(12), ss), 160)
  expect(folded).toMatch(/SESSIONS 1 · 1×1 50% .*· \+\d+ accts /)
  const shown = (folded.match(/\d+×\d+ 50%/g) ?? []).length
  expect(shown + Number(/\+(\d+) accts/.exec(folded)?.[1])).toBe(12)
  for (let cols = 90; cols <= 200; cols++) for (const k of [0, 1, 3, 12]) {
    const t = head(view(many(k), ss), cols)
    expect(t).toContain(' STATUS HUD ')
    expect(t).toContain('SESSIONS 1')
    expect(Array.from(t).length).toBe(cols)
  }
})

test('pane: a row for each account, none folded, inside the width', async () => {
  const v = view(Array.from({ length: 9 }, (_, i) => A(i + 1, i === 2 ? null : 10 * i)), [S('a', 1), S('b', 3)])
  for (const w of [30, 44, 60, 80]) {
    const lines = drawPane(v, w).map(lineText)
    for (let n = 1; n <= 9; n++) expect(lines.filter(l => l.includes(`acct ${n} `) && l.includes('×')).length).toBe(1)
    for (const l of lines) expect(Array.from(l).length).toBeLessThanOrEqual(w)
  }
  const at = (n: number): string => drawPane(v, 60).map(lineText).find(l => l.includes(`acct ${n} `) && l.includes('×')) ?? ''
  expect(at(2)).toMatch(/acct 2 +×0 .*week 10%/)
  expect(at(3)).toMatch(/acct 3 +×1 .*week \?/)
})

test('each account has a color of its own in a row, a pill and the header; the first two keep theirs', async () => {
  const v = view([], [S('a', 1), S('b', 2), S('c', 3), S('d', 4)])
  const dots = (drawCompact(v, 200)[1] ?? []).flatMap(s => s.runs).filter(r => r.text.startsWith('●')).map(r => r.fg)
  expect(dots.slice(0, 2)).toEqual(['#58a6ff', '#b98cf0'])
  expect(new Set(dots).size).toBe(4)
  const inHead = drawBand(v, 200, 10)[0]!.flatMap(s => s.runs).filter(r => /^acct \d$/.test(r.text)).map(r => r.fg)
  expect(inHead).toEqual(dots)
})
