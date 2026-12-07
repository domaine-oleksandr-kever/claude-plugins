import { describe, expect } from 'claude-code/testing'
import { CLEAR_RESEED_MS, HOUR_MS, seedsTtl } from '../lib'
import { ENDPOINT_BODY, KEPT, MIN, SNAP, T0, compacted, logged, mainTurn, measure, ok, peek, peekCache, peekEvents, resumed, run, sibBase, start, test, world } from './world'

const debug = async ($: any): Promise<string> => (await $.command.run({ command: 'band-debug', args: '' })).text

describe('event log writers → band.events', () => {
  const at = (kind: string, text: string) => ({ atMs: T0, kind, text })

  test('session.start → session start, stamped with the clock', async ($, on) => {
    world(on)
    await start($)
    expect(await peekEvents($)).toEqual([at('session', 'start · band 9.9.9')])
  })

  test('band-resume.json logs its source once, at the next read; a later file (another atMs) logs again', async ($, on) => {
    const { w, clock } = world(on)
    resumed(w)
    await start($)
    await clock.advance(30_000)
    resumed(w, { source: 'fork' }, T0 + 30_000)
    await clock.advance(30_000)
    await clock.advance(30_000)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'session resume', 'session fork'])
  })

  test('session.end clear → session clear; other reasons log nothing', async ($, on) => {
    world(on)
    await start($)
    await $.session.end({ reason: 'resume', sessionId: 's1', resume: {} } as any)
    await $.session.end({ reason: 'clear', sessionId: 's1', resume: {} } as any)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'session clear'])
  })

  test('a /clear re-seeds the model, TTL and usage the new session id starts without, once the delay passes; no new lines', async ($, on) => {
    const { w, clock } = world(on)
    // band's state, held here in the host's place: it keeps state per session id, so a /clear empties it.
    const mem = new Map<string, { value: unknown; version: number }>()
    on('state.get', { plugin: 'band' } as any, async (_$: any, e: any) => ({ value: mem.get(e.key) ?? { value: undefined, version: 0 } }) as any)
    on('state.set', { plugin: 'band' } as any, async (_$: any, e: any) => {
      const version = (mem.get(e.key)?.version ?? 0) + 1
      mem.set(e.key, { value: e.value, version })
      return { value: { isSet: true, version } } as any
    })
    w.settings = { model: 'opus' }
    await start($)
    // A response bound the session: the re-seed takes the session's model, not the settings alias.
    await mainTurn($)
    await $.session.end({ reason: 'clear', sessionId: 's1', resume: {} } as any)
    const lines = mem.get('events')
    mem.clear()
    expect((await peek($)).model).toBeNull()
    if (lines) mem.set('events', lines)
    w.rateLimits = [{ kind: 'five_hour', percentUsed: 12 }]
    await clock.advance(CLEAR_RESEED_MS - 1)
    expect((await peek($)).model).toBeNull()
    await clock.advance(1)
    const p = await peek($)
    expect(p.model).toBe('claude-fable-5-1')
    expect(p.usage.rates.map((r: any) => r.pct)).toEqual([12])
    expect(p.cache.ttlMs).toBe(HOUR_MS)
    expect(p.tick).toBe(T0 + CLEAR_RESEED_MS)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'session clear'])
  })

  test('session.compact → trigger and token sizes; unknown sizes → the trigger alone; precompute, skip, subagent → nothing', async ($, on) => {
    const { w, clock } = world(on)
    await start($)
    await $.session.compact({ trigger: 'precompute', messages: KEPT } as any)
    await $.session.compact({ trigger: 'auto', agentId: 'a1', messages: KEPT } as any)
    w.compact = async () => ({ skip: 'blocked' })
    await $.session.compact({ trigger: 'manual', messages: KEPT } as any)
    w.compact = async () => ({ messages: KEPT, tokensBefore: 412_345, tokensAfter: 38_000 })
    await $.session.compact({ trigger: 'manual', messages: KEPT } as any)
    await clock.advance(MIN)
    w.compact = async () => ({ messages: KEPT })
    await $.session.compact({ trigger: 'auto', messages: KEPT } as any)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'compact manual 412k → 38k', 'compact auto'])
  })

  test('a measured fill below half → compact inferred with both counts, the fill stands and the cache stays warm; a small session → none', async ($, on) => {
    world(on)
    await start($)
    await measure($, { window: 200_000, percent: 5, tokens: 10_000 })
    await mainTurn($)
    await measure($, { window: 200_000, percent: 1.5, tokens: 3_000 })
    await measure($, { window: 200_000, percent: 72, tokens: 144_000 })
    await mainTurn($)
    await measure($, { window: 200_000, percent: 15, tokens: 30_000 })
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'compact inferred 144k → 30k'])
    const p = await peek($)
    expect([p.usage.ctxPct, p.usage.ctxTokens]).toEqual([15, 30_000])
    expect(p.cache.isCold).toBe(false)
  })

  test('the 30 s tick that reads the halved fill mid-turn infers it; the turn-end measure adds no second line', async ($, on) => {
    const { w, clock } = world(on)
    await start($)
    await measure($, { window: 200_000, percent: 72, tokens: 144_000 })
    await mainTurn($)
    w.context = { window: 200_000, percent: 15, tokens: 30_000 }
    await clock.advance(30_000)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'compact inferred 144k → 30k'])
    await measure($, { window: 200_000, percent: 16, tokens: 33_000 })
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'compact inferred 144k → 30k'])
  })

  test('a fill gone without /clear → compact inferred at the next tick: ctx —, cache cold; the next fill adds no line and the turn warms the cache', async ($, on) => {
    const { w, clock } = world(on)
    await start($)
    await measure($, { window: 200_000, percent: 72, tokens: 144_000 })
    await mainTurn($)
    w.context = { window: 200_000 }
    await clock.advance(30_000)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'compact inferred'])
    let p = await peek($)
    expect([p.usage.ctxPct, p.usage.ctxTokens, p.cache.isCold]).toEqual([null, null, true])
    await clock.advance(MIN)
    await measure($, { window: 200_000, percent: 15, tokens: 30_000 })
    await mainTurn($)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'compact inferred'])
    p = await peek($)
    expect([p.usage.ctxPct, p.cache.isCold]).toEqual([15, false])
  })

  test('a real report within 30 s of an inferred drop is the same compaction: no second line, the cache goes cold', async ($, on) => {
    const { w } = world(on)
    await start($)
    await measure($, { window: 200_000, percent: 72, tokens: 144_000 })
    await mainTurn($)
    await measure($, { window: 200_000, percent: 15, tokens: 30_000 })
    w.compact = async () => ({ messages: KEPT, tokensBefore: 144_000, tokensAfter: 30_000 })
    await $.session.compact({ trigger: 'manual', messages: KEPT } as any)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'compact inferred 144k → 30k'])
    expect((await peek($)).cache.isCold).toBe(true)
  })

  test('after a real compaction no reading infers another until a fill arrives, past the 30 s window too', async ($, on) => {
    const { w, clock } = world(on)
    await start($)
    await measure($, { window: 200_000, percent: 72, tokens: 144_000 })
    await $.session.compact({ trigger: 'manual', messages: KEPT } as any)
    w.context = { window: 200_000 }
    await clock.advance(2 * MIN)
    await measure($, { window: 200_000, percent: 15, tokens: 30_000 })
    await measure($, { window: 200_000, percent: 72, tokens: 144_000 })
    w.compact = async () => ({ messages: KEPT, tokensBefore: 144_000, tokensAfter: 30_000 })
    await $.session.compact({ trigger: 'manual', messages: KEPT } as any)
    w.context = { window: 200_000 }
    await clock.advance(2 * MIN)
    expect((await peek($)).usage.ctxPct).toBe(15)
    await measure($, { window: 200_000, percent: 16, tokens: 32_000 })
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'compact manual', 'compact manual 144k → 30k'])
    await measure($, { window: 200_000, percent: 72, tokens: 144_000 })
    await measure($, { window: 200_000, percent: 15, tokens: 30_000 })
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'compact manual', 'compact manual 144k → 30k', 'compact inferred 144k → 30k'])
  })

  test('Team login: a compaction no event reports → band-compact.json at the next tick: the kept count, cache cold, one line; the old fill the engine still answers never comes back', async ($, on) => {
    const { w, clock } = world(on)
    await start($)
    await measure($, { window: 1_000_000, percent: 28.3928, tokens: 283_928 })
    await mainTurn($)
    await clock.advance(30_000)
    compacted(w, {}, T0 + 40_000)
    await clock.advance(30_000)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'compact manual 284k → 39k'])
    let p = await peek($)
    expect([p.usage.ctxTokens, Math.round(p.usage.ctxPct), p.cache.isCold]).toEqual([39_025, 4, true])
    await clock.advance(30_000)
    p = await peek($)
    expect([p.usage.ctxTokens, p.cache.isCold]).toEqual([39_025, true])
    // The next request drops the old fill; its response measures the new one.
    w.context = { window: 1_000_000 }
    await clock.advance(30_000)
    await measure($, { window: 1_000_000, percent: 9.7, tokens: 97_000 })
    await mainTurn($)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'compact manual 284k → 39k'])
    p = await peek($)
    expect([p.usage.ctxTokens, p.cache.isCold]).toEqual([97_000, false])
  })

  test('band-compact.json without a record read → compact reported, ctx —; a file older than 60 s at first sight → nothing', async ($, on) => {
    const { w, clock } = world(on)
    await start($)
    await measure($, { window: 200_000, percent: 40, tokens: 80_000 })
    compacted(w, { trigger: null, tokensBefore: null, tokensAfter: null }, T0 - 61_000)
    await clock.advance(30_000)
    expect(await logged($)).toEqual(['session start · band 9.9.9'])
    compacted(w, { trigger: null, tokensBefore: null, tokensAfter: null }, T0 + 30_000)
    await clock.advance(30_000)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'compact reported'])
    const p = await peek($)
    expect([p.usage.ctxPct, p.cache.isCold]).toEqual([null, true])
  })

  test('a /compact: its band-compact.json applies 2 s after the command returns, not at the next refresh', async ($, on) => {
    const { w, clock } = world(on)
    on('command.run', { command: 'compact' }, async () => {
      compacted(w, {}, T0)
      return { text: '' }
    })
    await start($)
    await measure($, { window: 1_000_000, percent: 28.3928, tokens: 283_928 })
    await $.command.run({ command: 'compact', args: '', origin: { kind: 'composer' } } as any)
    await clock.advance(1_000)
    expect(await logged($)).toEqual(['session start · band 9.9.9'])
    await clock.advance(1_000)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'compact manual 284k → 39k'])
    expect([(await peek($)).usage.ctxTokens, (await peek($)).cache.isCold]).toEqual([39_025, true])
    await clock.advance(30_000)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'compact manual 284k → 39k'])
  })

  test('personal login: session.compact and the band-compact.json the same compaction leaves log one line', async ($, on) => {
    const { w, clock } = world(on)
    await start($)
    await measure($, { window: 200_000, percent: 72, tokens: 144_000 })
    w.compact = async () => ({ messages: KEPT, tokensBefore: 144_000, tokensAfter: 30_000 })
    await $.session.compact({ trigger: 'manual', messages: KEPT } as any)
    compacted(w, { tokensBefore: 144_000, tokensAfter: 30_000 }, T0)
    await clock.advance(30_000)
    await clock.advance(30_000)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'compact manual 144k → 30k'])
    expect((await peek($)).usage.ctxTokens).toBe(30_000)
  })

  test('a /model answer logs the new family once; the same answer again logs nothing', async ($, on) => {
    world(on)
    on('command.run', { command: 'model' }, async () => ({ text: 'Set model to `Opus 5.5` and saved as your default for new sessions' }))
    await start($)
    await run($, 'model', 'opus')
    await run($, 'model', 'opus')
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'model opus'])
  })

  test('the rate alarm logs its toast text once per alarm', async ($, on) => {
    const { w } = world(on)
    await start($)
    await measure($, { window: 200_000, percent: 10 }, [{ kind: 'five_hour', percentUsed: 91 }])
    await measure($, { window: 200_000, percent: 10 }, [{ kind: 'five_hour', percentUsed: 92 }])
    expect(w.toasts).toEqual(['5h window: 91% used'])
    expect(await peekEvents($)).toEqual([at('session', 'start · band 9.9.9'), at('rate', '5h window: 91% used')])
  })

  test('BAND_EVENT_LOG=0 → nothing recorded, the toasts unchanged', async ($, on) => {
    const { w } = world(on, {}, { BAND_EVENT_LOG: '0' })
    await start($)
    w.compact = async () => ({ messages: KEPT, tokensBefore: 412_345, tokensAfter: 38_000 })
    await $.session.compact({ trigger: 'manual', messages: KEPT } as any)
    await measure($, { window: 200_000, percent: 10 }, [{ kind: 'five_hour', percentUsed: 91 }])
    expect(w.toasts).toEqual(['5h window: 91% used'])
    expect(await peekEvents($)).toEqual([])
  })
})

describe('the model atom before and after the first response', () => {
  const ctx = { window: 200_000, percent: 10 }

  test('the settings model fills it at start; the process default the session answers is never adopted; the first response replaces it', async ($, on) => {
    const { w } = world(on)
    w.settings = { model: 'opus' }
    w.model = 'claude-sonnet-5-5'
    await start($)
    expect((await peek($)).model).toBe('opus')
    await measure($, ctx)
    expect((await peek($)).model).toBe('opus')
    w.model = 'claude-opus-5-5'
    await mainTurn($, undefined, 'claude-opus-5-5')
    expect((await peek($)).model).toBe('claude-opus-5-5')
    await measure($, ctx)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'model claude-opus-5-5'])
    w.model = 'claude-haiku-5-5'
    await measure($, ctx)
    expect((await peek($)).model).toBe('claude-haiku-5-5')
  })

  test('a subagent turn binds nothing: the measure after it still ignores the session answer', async ($, on) => {
    const { w } = world(on)
    w.settings = { model: 'opus' }
    w.model = 'claude-sonnet-5-5'
    await start($)
    await mainTurn($, 'a1', 'claude-haiku-5-5')
    await measure($, ctx)
    expect((await peek($)).model).toBe('opus')
  })

  for (const [name, settings] of [['default', { model: 'default' }], ['absent', {}], ['empty', { model: '' }], ['not a string', { model: 7 }]] as const) {
    test(`settings model ${name} → null until the first response`, async ($, on) => {
      const { w } = world(on)
      w.settings = settings
      w.model = 'claude-sonnet-5-5'
      await start($)
      await measure($, ctx)
      expect((await peek($)).model).toBeNull()
      await mainTurn($, undefined, 'claude-fable-5-1')
      expect((await peek($)).model).toBe('claude-fable-5-1')
    })
  }

  test('a response whose usage names no model binds the session: the next measure reads it', async ($, on) => {
    const { w } = world(on)
    w.settings = {}
    w.model = 'claude-opus-5-5'
    await start($)
    await mainTurn($)
    expect((await peek($)).model).toBeNull()
    await measure($, ctx)
    expect((await peek($)).model).toBe('claude-opus-5-5')
  })

  test('a pinned [1m] id stays when a response names the same model without it', async ($, on) => {
    const { w } = world(on)
    w.settings = {}
    w.model = 'claude-opus-5-5[1m]'
    await start($)
    await mainTurn($)
    await measure($, ctx)
    await mainTurn($, undefined, 'claude-opus-5-5')
    expect((await peek($)).model).toBe('claude-opus-5-5[1m]')
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'model claude-opus-5-5[1m]'])
  })

  /** A `/model` whose answer names no model: it saves `alias` to the settings as it switches. */
  const modelCommand = (on: any, w: any) =>
    on('command.run', { command: 'model' }, async (_$: any, e: any) => {
      w.settings = { model: e.args }
      return { text: `Switched to ${e.args}` }
    })

  test('a /model answer that names no model → the settings it saved: a new family is adopted and logged once', async ($, on) => {
    const { w } = world(on)
    modelCommand(on, w)
    w.settings = { model: 'sonnet' }
    w.model = 'claude-sonnet-5-5'
    await start($)
    expect((await peek($)).model).toBe('sonnet')
    expect((await run($, 'model', 'opus')).text).toBe('Switched to opus')
    expect((await peek($)).model).toBe('opus')
    await run($, 'model', 'opus')
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'model opus'])
  })

  test('an id a response named stays when /model saves an alias of its family: the alias is only recorded', async ($, on) => {
    const { w } = world(on)
    modelCommand(on, w)
    w.settings = { model: 'sonnet' }
    await start($)
    await mainTurn($, undefined, 'claude-opus-5-5')
    await run($, 'model', 'opus')
    expect((await peek($)).model).toBe('claude-opus-5-5')
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'model claude-opus-5-5'])
  })

  /** A host whose `/model` answers `text` and leaves the settings as they were. */
  const answering = (on: any, text: string) => on('command.run', { command: 'model' }, async () => ({ text }))
  const SONNET = 'Set model to `Sonnet 5.5` and saved as your default for new sessions'

  test('a pick in the dialog of this session\'s bare /model shows by the next 30 s refresh; a later setting does not', async ($, on) => {
    const { w, clock } = world(on)
    answering(on, '')
    w.settings = { model: 'sonnet' }
    await start($)
    await run($, 'model')
    expect((await peek($)).model).toBe('sonnet')
    w.settings = { model: 'opus' }
    await clock.advance(30_000)
    expect((await peek($)).model).toBe('opus')
    w.settings = { model: 'haiku' }
    await clock.advance(30_000)
    expect((await peek($)).model).toBe('opus')
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'model opus'])
  })

  test('a bare /model dialog closed with no pick: a setting saved past its window is not this session\'s', async ($, on) => {
    const { w, clock } = world(on)
    answering(on, '')
    w.settings = { model: 'sonnet' }
    await start($)
    await run($, 'model')
    await clock.advance(3 * MIN)
    w.settings = { model: 'opus' }
    await clock.advance(30_000)
    expect((await peek($)).model).toBe('sonnet')
  })

  test('another session\'s /model saving the settings leaves the model alone, before and after the first response', async ($, on) => {
    const { w, clock } = world(on)
    w.settings = { model: 'opus' }
    w.model = 'claude-opus-5-5'
    await start($)
    w.settings = { model: 'fable' }
    await clock.advance(30_000)
    expect((await peek($)).model).toBe('opus')
    await mainTurn($, undefined, 'claude-opus-5-5')
    w.settings = { model: 'haiku' }
    await clock.advance(30_000)
    await clock.advance(30_000)
    expect([(await peek($)).model, (await peekCache($)).isCold]).toEqual(['claude-opus-5-5', false])
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'model claude-opus-5-5'])
  })

  test('a bare /model closed with no pick leaves the model alone, though another session saved the settings before it', async ($, on) => {
    const { w, clock } = world(on)
    answering(on, '')
    w.settings = { model: 'opus' }
    w.model = 'claude-opus-5-5'
    await start($)
    await mainTurn($, undefined, 'claude-opus-5-5')
    await clock.advance(30_000)
    w.settings = { model: 'fable' }
    await clock.advance(10_000)
    await run($, 'model')
    await clock.advance(30_000)
    expect([(await peek($)).model, (await peekCache($)).isCold]).toEqual(['claude-opus-5-5', false])
  })

  test('a typed /model whose answer names no model opens no dialog: a later setting is another session\'s', async ($, on) => {
    const { w, clock } = world(on)
    answering(on, "Model 'bogus' not found")
    w.settings = { model: 'opus' }
    w.model = 'claude-opus-5-5'
    await start($)
    await mainTurn($, undefined, 'claude-opus-5-5')
    await run($, 'model', 'bogus')
    w.settings = { model: 'fable' }
    await clock.advance(30_000)
    await clock.advance(30_000)
    expect([(await peek($)).model, (await peekCache($)).isCold]).toEqual(['claude-opus-5-5', false])
  })

  test('a dialog pick of the [1m] alias of the family the session runs keeps the id and the warm cache', async ($, on) => {
    const { w, clock } = world(on)
    answering(on, '')
    w.settings = { model: 'opus' }
    w.model = 'claude-opus-5-5'
    await start($)
    await mainTurn($, undefined, 'claude-opus-5-5')
    await run($, 'model')
    w.settings = { model: 'opus[1m]' }
    await clock.advance(30_000)
    expect([(await peek($)).model, (await peekCache($)).isCold]).toEqual(['claude-opus-5-5', false])
  })

  test('a response on the dialog\'s pick before the next refresh closes the dialog: the cache it wrote stays warm', async ($, on) => {
    const { w, clock } = world(on)
    answering(on, '')
    w.settings = { model: 'sonnet' }
    w.model = 'claude-sonnet-5-5'
    await start($)
    await mainTurn($, undefined, 'claude-sonnet-5-5')
    await run($, 'model')
    w.settings = { model: 'haiku' }
    w.model = 'claude-haiku-5-5'
    await clock.advance(5_000)
    await mainTurn($, undefined, 'claude-haiku-5-5')
    await clock.advance(30_000)
    expect([(await peek($)).model, (await peekCache($)).isCold]).toEqual(['claude-haiku-5-5', false])
  })

  test('a dialog pick of the model another session already saved changes no setting: the first response names it', async ($, on) => {
    const { w, clock } = world(on)
    answering(on, '')
    w.settings = { model: 'opus' }
    await start($)
    w.settings = { model: 'fable' }
    await clock.advance(30_000)
    await run($, 'model')
    await clock.advance(30_000)
    expect((await peek($)).model).toBe('opus')
    await mainTurn($, undefined, 'claude-fable-5-1')
    expect((await peek($)).model).toBe('claude-fable-5-1')
  })

  test('a dialog pick of another family once bound: the cache goes cold and the refreshes ignore the old id the session still answers', async ($, on) => {
    const { w, clock } = world(on)
    answering(on, '')
    w.settings = { model: 'sonnet' }
    w.model = 'claude-sonnet-5-5'
    await start($)
    await mainTurn($, undefined, 'claude-sonnet-5-5')
    await run($, 'model')
    w.settings = { model: 'haiku' }
    await clock.advance(30_000)
    expect([(await peek($)).model, (await peekCache($)).isCold]).toEqual(['haiku', true])
    await clock.advance(30_000)
    expect((await peek($)).model).toBe('haiku')
    w.model = 'claude-haiku-5-5'
    await clock.advance(30_000)
    expect((await peek($)).model).toBe('claude-haiku-5-5')
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'model claude-sonnet-5-5', 'model haiku', 'model claude-haiku-5-5'])
  })

  test('a switch no /model run reports (the desktop menu) shows by the next refresh once a response bound the session, not before', async ($, on) => {
    const { w, clock } = world(on)
    w.settings = { model: 'opus' }
    w.model = 'claude-sonnet-5-5'
    await start($)
    await clock.advance(30_000)
    expect((await peek($)).model).toBe('opus')
    w.model = 'claude-opus-5-5'
    await mainTurn($, undefined, 'claude-opus-5-5')
    w.model = 'claude-sonnet-5-5'
    await clock.advance(30_000)
    expect((await peek($)).model).toBe('claude-sonnet-5-5')
    await clock.advance(30_000)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'model claude-opus-5-5', 'model claude-sonnet-5-5'])
  })

  test('a typed /model to another family: the refreshes ignore the old id the session still answers until it answers the new one', async ($, on) => {
    const { w, clock } = world(on)
    answering(on, 'Set model to `Haiku 5.5` and saved as your default for new sessions')
    w.model = 'claude-sonnet-5-5'
    w.settings = { model: 'sonnet' }
    await start($)
    await mainTurn($, undefined, 'claude-sonnet-5-5')
    await run($, 'model', 'haiku')
    await clock.advance(30_000)
    await clock.advance(30_000)
    expect((await peek($)).model).toBe('haiku')
    w.model = 'claude-haiku-5-5'
    await clock.advance(30_000)
    expect((await peek($)).model).toBe('claude-haiku-5-5')
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'model claude-sonnet-5-5', 'model haiku', 'model claude-haiku-5-5'])
  })

  test('desktop: no model from the settings at start; the first response names it', async ($, on) => {
    const { w, clock } = world(on)
    w.surfaces = ['desktop']
    w.settings = { model: 'fable' }
    w.model = 'claude-sonnet-5-5'
    await start($, 'desktop')
    await clock.advance(30_000)
    expect((await peek($)).model).toBeNull()
    await mainTurn($, undefined, 'claude-opus-5-5')
    expect((await peek($)).model).toBe('claude-opus-5-5')
  })

  test('a /model answer names the family at once; stale settings, their catching up and a later setting change nothing', async ($, on) => {
    const { w, clock } = world(on)
    answering(on, SONNET)
    w.settings = { model: 'opus' }
    await start($)
    expect((await run($, 'model', 'sonnet')).text).toBe(SONNET)
    expect((await peek($)).model).toBe('sonnet')
    await clock.advance(30_000)
    expect((await peek($)).model).toBe('sonnet')
    w.settings = { model: 'sonnet' }
    await clock.advance(30_000)
    expect((await peek($)).model).toBe('sonnet')
    w.settings = { model: 'haiku' }
    await clock.advance(30_000)
    expect((await peek($)).model).toBe('sonnet')
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'model sonnet'])
  })

  test('before any response a /model compares with the shown model, not the process default the session answers', async ($, on) => {
    const { w } = world(on)
    answering(on, 'Set model to `Opus 5.5` and saved as your default for new sessions')
    w.model = 'claude-sonnet-5-5'
    w.settings = { model: 'opus' }
    await start($)
    await run($, 'model', 'opus')
    expect([(await peek($)).model, (await peekCache($)).isCold]).toEqual(['opus', false])
  })

  for (const text of ['Set model to `Haiku 5.5` for this session only', 'Set model to `Haiku 5.5` and saved as your default for new sessions', 'Set model to Haiku 5.5']) {
    test(`the answer "${text}" names haiku`, async ($, on) => {
      const { w } = world(on)
      answering(on, text)
      w.settings = { model: 'sonnet' }
      await start($)
      await run($, 'model', 'haiku')
      expect((await peek($)).model).toBe('haiku')
    })
  }

  test('a [1m] pick answers its family word first', async ($, on) => {
    const { w } = world(on)
    answering(on, 'Set model to `Opus 5.5 (1M context)` and saved as your default for new sessions')
    w.settings = { model: 'sonnet' }
    await start($)
    await run($, 'model', 'opus[1m]')
    expect((await peek($)).model).toBe('opus')
  })

  test('a /model answer naming another family: the cache goes cold and the measure after it ignores the old id the session still answers', async ($, on) => {
    const { w } = world(on)
    answering(on, 'Set model to `Haiku 5.5` and saved as your default for new sessions')
    w.model = 'claude-sonnet-5-5'
    w.settings = { model: 'sonnet' }
    await start($)
    await mainTurn($, undefined, 'claude-sonnet-5-5')
    expect((await peekCache($)).isCold).toBe(false)
    await run($, 'model', 'haiku')
    expect([(await peek($)).model, (await peekCache($)).isCold]).toEqual(['haiku', true])
    await measure($, { window: 200_000, percent: 10 })
    expect((await peek($)).model).toBe('haiku')
    w.model = 'claude-haiku-5-5'
    await measure($, { window: 200_000, percent: 10 })
    expect((await peek($)).model).toBe('claude-haiku-5-5')
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'model claude-sonnet-5-5', 'model haiku', 'model claude-haiku-5-5'])
  })

  test('a /model answer naming the session\'s own family keeps the id and the warm cache', async ($, on) => {
    const { w } = world(on)
    answering(on, SONNET)
    w.model = 'claude-sonnet-5-5'
    w.settings = { model: 'opus' }
    await start($)
    await mainTurn($, undefined, 'claude-sonnet-5-5')
    await run($, 'model', 'sonnet')
    expect([(await peek($)).model, (await peekCache($)).isCold]).toEqual(['claude-sonnet-5-5', false])
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'model claude-sonnet-5-5'])
  })
})

describe('TTL learning in band\'s store under billedCacheTtlMs', () => {
  test('no band-resume.json, or one older than 60 s at first sight, leaves the anchor unset and logs nothing', async ($, on) => {
    const { w, clock } = world(on)
    await start($)
    resumed(w, {}, T0 - 61_000)
    await clock.advance(30_000)
    expect((await peekCache($)).anchorMs).toBeNull()
    expect(await logged($)).toEqual(['session start · band 9.9.9'])
  })

  test('a band-resume.json whose anchor is older than the last response keeps the turn\'s anchor and still logs', async ($, on) => {
    const { w, clock } = world(on)
    await start($)
    await mainTurn($)
    const turnAnchor = (await peekCache($)).anchorMs
    resumed(w, {}, T0)
    await clock.advance(30_000)
    expect((await peekCache($)).anchorMs).toBe(turnAnchor)
    expect(await logged($)).toEqual(['session start · band 9.9.9', 'session resume'])
  })

  for (const [name, env, stored] of [
    ['billed', { ANTHROPIC_API_KEY: 'k' }, [{ key: 'billedCacheTtlMs', value: 3_600_000 }]],
    ['on a claude.ai account', {}, []],
  ] as const) {
    test(`an Agent result with 1 h cache writes learns 1 h; ${name} it is ${stored.length ? 'stored' : 'not stored'}`, async ($, on) => {
      const { w } = world(on, {}, env)
      on('tool.call', { tool: 'Agent' }, async () => ({
        result: { usage: { cache_creation: { ephemeral_1h_input_tokens: 1200, ephemeral_5m_input_tokens: 0 } } },
      }) as never)
      await start($)
      await $.tool.call({ tool: 'Agent', description: 'x', prompt: 'y' } as any)
      expect(await peekCache($)).toMatchObject({ ttlMs: 3_600_000, ttlSource: 'agent' })
      expect(w.storeSets).toEqual(stored)
    })
  }

  test('a fresh billed session.start reads the stored TTL', async ($, on) => {
    world(on, { billedCacheTtlMs: 3_600_000 }, { ANTHROPIC_API_KEY: 'k' })
    await start($)
    expect(await peekCache($)).toMatchObject({ ttlMs: 3_600_000, ttlSource: 'store' })
  })

  test('a billed session ignores a 1 h remembered from a claude.ai session under the old key', async ($, on) => {
    world(on, { cacheTtlMs: 3_600_000 }, { ANTHROPIC_API_KEY: 'k' })
    await start($)
    expect(await peekCache($)).toMatchObject({ ttlMs: 300_000, ttlSource: 'default' })
  })

  test('a claude.ai session does not read the store: 1 h is its default', async ($, on) => {
    world(on, { billedCacheTtlMs: 300_000 })
    await start($)
    expect(await peekCache($)).toMatchObject({ ttlMs: 3_600_000, ttlSource: 'default' })
  })

  test('without a stored TTL, auto starts at 1 h on a claude.ai account and 5 min under an API key', async ($, on) => {
    world(on)
    await start($)
    expect(await peekCache($)).toMatchObject({ ttlMs: 3_600_000, ttlSource: 'default' })
  })

  for (const name of ['ANTHROPIC_API_KEY', 'CLAUDE_CODE_USE_BEDROCK', 'CLAUDE_CODE_USE_VERTEX', 'CLAUDE_CODE_USE_FOUNDRY']) {
    test(`${name} set → auto starts at 5 min`, async ($, on) => {
      world(on, {}, { [name]: '1' })
      await start($)
      expect(await peekCache($)).toMatchObject({ ttlMs: 300_000, ttlSource: 'default' })
    })
  }

  for (const name of ['CLAUDE_CODE_USE_BEDROCK', 'CLAUDE_CODE_USE_VERTEX', 'CLAUDE_CODE_USE_FOUNDRY']) {
    for (const value of ['0', '', 'false']) {
      test(`${name}=${JSON.stringify(value)} is off → auto starts at 1 h`, async ($, on) => {
        world(on, {}, { [name]: value })
        await start($)
        expect(await peekCache($)).toMatchObject({ ttlMs: 3_600_000, ttlSource: 'default' })
      })
    }
  }

  test('an empty ANTHROPIC_API_KEY bills nothing → auto starts at 1 h', async ($, on) => {
    world(on, {}, { ANTHROPIC_API_KEY: '' })
    await start($)
    expect(await peekCache($)).toMatchObject({ ttlMs: 3_600_000, ttlSource: 'default' })
  })

  test('rate windows mean a subscription → 1 h, from the start reading or a measurement', async ($, on) => {
    const { w } = world(on)
    w.rateLimits = [{ kind: 'five_hour', percentUsed: 2 }]
    await start($)
    expect(await peekCache($)).toMatchObject({ ttlMs: 3_600_000, ttlSource: 'subscription' })
  })

  test('a measurement with rate windows adopts 1 h once; a stored, forced or reported TTL wins', async ($, on) => {
    world(on, {}, { ANTHROPIC_API_KEY: 'k' })
    await start($)
    expect(await peekCache($)).toMatchObject({ ttlMs: 300_000, ttlSource: 'default' })
    await measure($, { window: 200_000, percent: 10 }, [{ kind: 'seven_day', percentUsed: 17 }])
    expect(await peekCache($)).toMatchObject({ ttlMs: 3_600_000, ttlSource: 'subscription' })
    await measure($, { window: 200_000, percent: 10 }, [])
    expect(await peekCache($)).toMatchObject({ ttlMs: 3_600_000, ttlSource: 'subscription' })
  })

  test('a stored 5m TTL yields to the subscription rule; a reported or forced one does not', async ($, on) => {
    world(on, { billedCacheTtlMs: 300_000 }, { ANTHROPIC_API_KEY: 'k' })
    await start($)
    expect(await peekCache($)).toMatchObject({ ttlMs: 300_000, ttlSource: 'store' })
    await measure($, { window: 200_000, percent: 10 }, [{ kind: 'five_hour', percentUsed: 2 }])
    expect(await peekCache($)).toMatchObject({ ttlMs: 3_600_000, ttlSource: 'subscription' })
  })

  test('a forced 5m TTL survives rate windows', { options: { cacheTtl: '5m' } }, async ($, on) => {
    world(on)
    await start($)
    await measure($, { window: 200_000, percent: 10 }, [{ kind: 'five_hour', percentUsed: 2 }])
    expect(await peekCache($)).toMatchObject({ ttlMs: 300_000, ttlSource: 'option' })
  })
})

describe('a reload (a /config change runs session.start again)', () => {
  test('no second session start line; a TTL learned from the subscription stays', async ($, on) => {
    const { w } = world(on)
    w.rateLimits = [{ kind: 'five_hour', percentUsed: 2 }]
    await start($)
    expect(await peekCache($)).toMatchObject({ ttlMs: HOUR_MS, ttlSource: 'subscription' })
    await start($)
    expect(await logged($)).toEqual(['session start · band 9.9.9'])
    expect(await peekCache($)).toMatchObject({ ttlMs: HOUR_MS, ttlSource: 'subscription' })
  })

  test('an Agent-learned TTL survives a reload', async ($, on) => {
    world(on, {}, { ANTHROPIC_API_KEY: 'k' })
    on('tool.call', { tool: 'Agent' }, async () => ({
      result: { usage: { cache_creation: { ephemeral_1h_input_tokens: 1200, ephemeral_5m_input_tokens: 0 } } },
    }) as never)
    await start($)
    await $.tool.call({ tool: 'Agent', description: 'x', prompt: 'y' } as any)
    expect(await peekCache($)).toMatchObject({ ttlMs: 3_600_000, ttlSource: 'agent' })
    await start($)
    expect(await peekCache($)).toMatchObject({ ttlMs: 3_600_000, ttlSource: 'agent' })
  })

  test('a forced TTL is applied again on a reload', { options: { cacheTtl: '1h' } }, async ($, on) => {
    world(on, {}, { ANTHROPIC_API_KEY: 'k' })
    await start($)
    await start($)
    expect(await peekCache($)).toMatchObject({ ttlMs: HOUR_MS, ttlSource: 'option' })
    expect(await logged($)).toEqual(['session start · band 9.9.9'])
  })

  test('seedsTtl: a first start and a forced TTL seed; leaving a forced TTL seeds; a learned one stays', () => {
    expect(seedsTtl(false, null, 'default')).toBe(true)
    expect(seedsTtl(true, HOUR_MS, 'subscription')).toBe(true)
    expect(seedsTtl(true, null, 'option')).toBe(true)
    for (const source of ['store', 'agent', 'subscription', 'default'] as const) {
      expect(seedsTtl(true, null, source)).toBe(false)
    }
  })

  test('after a second start the figures keep refreshing and still one start line', async ($, on) => {
    const { w, clock } = world(on)
    await start($)
    await start($)
    w.context = { window: 200_000, percent: 33 }
    await clock.advance(30_000)
    expect(await peekEvents($)).toHaveLength(1)
    expect((await debug($))).toContain('"ctxPct":33')
  })
})

describe('/band-debug', () => {
  test("prints 'band debug', band.info, the usage figures and base's task as {workId, branch}", async ($, on) => {
    world(on, {}, { SIB_BASE_PROGRESS: JSON.stringify(SNAP) })
    await start($)
    const text = await debug($)
    expect(text.split('\n')[0]).toBe('band debug')
    expect(text).toMatch(/^info: \{"v":1,"version":"[^"]+","disabled":false\}$/m)
    expect(text).toMatch(/^cache: \{/m)
    expect(text).toMatch(/^usage atom: \{"ctxPct":null/m)
    expect(text).toContain('progress: {"workId":"ELC-1591","branch":"feature/ELC-1591-x"}')
  })

  test('without base the task line is null; a malformed snapshot shows nulls, never throws', async ($, on) => {
    const { w } = world(on)
    await start($)
    expect(await debug($)).toContain('progress: null')
    w.vars.SIB_BASE_PROGRESS = JSON.stringify({ workId: 5, branch: ['x'] })
    await sibBase($)
    expect(await debug($)).toContain('progress: {"workId":null,"branch":null}')
  })

  test('disabled shows in the info line', { options: { disabled: true } }, async ($, on) => {
    world(on)
    await start($)
    expect(await debug($)).toMatch(/^info: \{"v":1,"version":"[^"]+","disabled":true\}$/m)
  })
})

describe('the claude.ai usage endpoint', () => {
  const BEARER = { handle: 'h1', kind: 'bearer' as const }
  const CTX = { window: 200_000, percent: 10 }
  const rates = async ($: any) => (await peek($)).usage.rates.map((r: any) => `${r.label} ${r.pct}`)

  test('a measurement keeps its windows and values; the endpoint adds the ones it lacks, 7d·fable among them', async ($, on) => {
    const { w } = world(on)
    w.auth = BEARER
    await start($)
    await measure($, CTX, [{ kind: 'five_hour', percentUsed: 70 }, { kind: 'seven_day', percentUsed: 30 }])
    expect(await rates($)).toEqual(['5h 70', '7d 30', '7d·sonnet 5', '7d·fable 12'])
    expect(w.fetches).toEqual([
      { url: 'https://api.anthropic.com/api/oauth/usage', init: { headers: { 'anthropic-beta': 'oauth-2025-04-20', 'Content-Type': 'application/json' }, auth: 'h1' } },
    ])
  })

  test('a measurement listing 7d before 5h still draws 5h first, the per-model weekly windows after 7d', async ($, on) => {
    const { w } = world(on)
    w.auth = BEARER
    await start($)
    await measure($, CTX, [{ kind: 'seven_day', percentUsed: 48 }, { kind: 'five_hour', percentUsed: 0 }])
    expect(await rates($)).toEqual(['5h 0', '7d 48', '7d·sonnet 5', '7d·fable 12'])
  })

  test('the desktop measures no window: the endpoint supplies every one, and they mean a subscription', async ($, on) => {
    const { w } = world(on, {}, { ANTHROPIC_API_KEY: '' })
    w.auth = BEARER
    w.surfaces = ['desktop']
    await start($, 'desktop')
    await measure($, CTX, [])
    expect(await rates($)).toEqual(['5h 61', '7d 34', '7d·sonnet 5', '7d·fable 12'])
    expect((await peek($)).usage.rates[0].resetsAt).toBe('2026-10-16T14:05:00Z')
    expect(await peekCache($)).toMatchObject({ ttlMs: HOUR_MS })
  })

  test('no claude.ai login: no request, the measured windows alone, no toast', async ($, on) => {
    const { w } = world(on)
    await start($)
    await measure($, CTX, [{ kind: 'five_hour', percentUsed: 70 }])
    expect(w.fetches).toEqual([])
    expect(await rates($)).toEqual(['5h 70'])
    expect(w.toasts).toEqual([])
    expect(await debug($)).toContain(`endpoint: {"at":${T0},"ok":false,"error":"no claude.ai login","windows":[]}`)
  })

  test('an API-key credential is not sent to the endpoint', async ($, on) => {
    const { w } = world(on)
    w.auth = { handle: 'h2', kind: 'api-key' }
    await start($)
    await measure($, CTX, [])
    expect(w.fetches).toEqual([])
  })

  for (const [name, answer, line] of [
    ['a rejected request', async () => ({ deny: 'refused: nonessential traffic is off\nmore' }), 'refused: nonessential traffic is off'],
    ['a 500', async () => ({ status: 500, ok: false, headers: {}, text: 'oops' }), '"status":500'],
    ['a body that is not JSON', async () => ({ status: 200, ok: true, headers: {}, text: '<html>' }), '"error":"'],
    ['a JSON body that is not an object', async () => ok([1]), '"error":"body is not a JSON object"'],
  ] as const) {
    test(`${name} keeps the last good windows, toasts nothing and shows in /band-debug`, async ($, on) => {
      const { w, clock } = world(on)
      w.auth = BEARER
      await start($)
      w.http = answer as any
      await clock.advance(5 * MIN)
      expect(w.fetches).toHaveLength(2)
      await measure($, CTX, [])
      expect(await rates($)).toEqual(['5h 61', '7d 34', '7d·sonnet 5', '7d·fable 12'])
      expect(w.toasts).toEqual([])
      const text = await debug($)
      expect(text).toMatch(/^endpoint: \{"at":\d+,"ok":false,/m)
      expect(text).toContain(line)
    })
  }

  test('asked at most once per 5 min, success or not; again once 5 min have passed', async ($, on) => {
    const { w, clock } = world(on)
    w.auth = BEARER
    await start($)
    await measure($, CTX, [])
    await measure($, CTX, [])
    expect(w.fetches).toHaveLength(1)
    await clock.advance(4 * MIN)
    await measure($, CTX, [])
    expect(w.fetches).toHaveLength(1)
    w.http = async () => ok({ ...ENDPOINT_BODY, five_hour: { utilization: 64, resets_at: null } })
    await clock.advance(MIN)
    expect(w.fetches).toHaveLength(2)
    expect(await rates($)).toEqual(['5h 64', '7d 34', '7d·sonnet 5', '7d·fable 12'])
  })

  test('without a login at first, it asks again after 5 min and fills in then', async ($, on) => {
    const { w, clock } = world(on)
    await start($)
    w.auth = BEARER
    await measure($, CTX, [])
    expect(w.fetches).toHaveLength(0)
    await clock.advance(5 * MIN)
    expect(w.fetches).toHaveLength(1)
    expect(await rates($)).toEqual(['5h 61', '7d 34', '7d·sonnet 5', '7d·fable 12'])
  })

  test('BAND_USAGE_ENDPOINT=0 → no request, and /band-debug says so', async ($, on) => {
    const { w, clock } = world(on, {}, { BAND_USAGE_ENDPOINT: '0' })
    w.auth = BEARER
    await start($)
    await measure($, CTX, [])
    await clock.advance(6 * MIN)
    expect(w.fetches).toEqual([])
    expect(await rates($)).toEqual([])
    expect(await debug($)).toContain('endpoint: {"at":null,"ok":false,"error":"BAND_USAGE_ENDPOINT=0","windows":[]}')
  })

  test('a request that never answers delays no measure and the alarm, and times out so the next poll runs', async ($, on) => {
    const { w, clock } = world(on)
    w.auth = BEARER
    w.http = () => new Promise(() => {})
    await start($)
    await measure($, CTX, [{ kind: 'five_hour', percentUsed: 50 }])
    w.rateLimits = [{ kind: 'five_hour', percentUsed: 95 }]
    await measure($, CTX, w.rateLimits)
    expect(await rates($)).toEqual(['5h 95'])
    expect(w.toasts).toHaveLength(1)
    await clock.advance(10_000)
    expect(await debug($)).toContain('"error":"timeout"')
    w.http = async () => ok()
    await clock.advance(5 * MIN)
    expect(w.fetches).toHaveLength(2)
    expect(await rates($)).toEqual(['5h 95', '7d 34', '7d·sonnet 5', '7d·fable 12'])
  })

  test('an endpoint window past its reset time goes while the requests fail', async ($, on) => {
    const { w, clock } = world(on)
    w.auth = BEARER
    w.http = async () => ok({ ...ENDPOINT_BODY, five_hour: { utilization: 95, resets_at: new Date(T0 + 7 * MIN).toISOString() } })
    await start($)
    await measure($, CTX, [])
    expect(await rates($)).toEqual(['5h 95', '7d 34', '7d·sonnet 5', '7d·fable 12'])
    w.http = async () => ({ deny: 'refused' })
    await clock.advance(10 * MIN)
    await measure($, CTX, [])
    expect(await rates($)).toEqual(['7d 34', '7d·sonnet 5', '7d·fable 12'])
  })

  test('a claude.ai login that goes away takes its endpoint windows with it', async ($, on) => {
    const { w, clock } = world(on)
    w.auth = BEARER
    await start($)
    await measure($, CTX, [])
    expect(await rates($)).toHaveLength(4)
    w.auth = null
    await clock.advance(5 * MIN)
    expect(await rates($)).toEqual([])
    expect(await debug($)).toMatch(/"error":"no claude\.ai login","windows":\[\]/)
  })

  test('after a /clear the seed brings the cached endpoint windows into the new session without a request', async ($, on) => {
    const { w, clock } = world(on)
    w.auth = BEARER
    const mem = new Map<string, { value: unknown; version: number }>()
    on('state.get', { plugin: 'band' } as any, async (_$: any, e: any) => ({ value: mem.get(e.key) ?? { value: undefined, version: 0 } }) as any)
    on('state.set', { plugin: 'band' } as any, async (_$: any, e: any) => {
      const version = (mem.get(e.key)?.version ?? 0) + 1
      mem.set(e.key, { value: e.value, version })
      return { value: { isSet: true, version } } as any
    })
    await start($)
    await measure($, CTX, [])
    expect(await rates($)).toEqual(['5h 61', '7d 34', '7d·sonnet 5', '7d·fable 12'])
    await $.session.end({ reason: 'clear', sessionId: 's1', resume: {} } as any)
    mem.clear()
    await clock.advance(CLEAR_RESEED_MS)
    expect(await rates($)).toEqual(['5h 61', '7d 34', '7d·sonnet 5', '7d·fable 12'])
    expect(w.fetches).toHaveLength(1)
  })

  test('/band-debug shows the last answer as its windows, never the body', async ($, on) => {
    const { w } = world(on)
    w.auth = BEARER
    await start($)
    const text = await debug($)
    expect(text).toContain(
      `endpoint: {"at":${T0},"ok":true,"status":200,"windows":[{"kind":"five_hour","pct":61},{"kind":"seven_day","pct":34},{"kind":"seven_day_sonnet","pct":5},{"kind":"seven_day_fable","pct":12}]}`,
    )
    expect(text).not.toContain('extra_usage')
  })
})
