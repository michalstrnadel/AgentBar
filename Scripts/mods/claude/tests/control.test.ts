import { describe, expect, test } from 'claude-code/testing'

import { SESSION, START, sidecarOf, worldOf } from './world'

const ROOT = '/Users/me/.agentbar'
const BOX = `${ROOT}/prompts.d/sess-1.json`
const OPUS = 'claude-opus-5-6'
const TURN = { answer: 'ok', durationMs: 5, turnId: 't1', reason: 'answer' } as const

type Options = { menu?: string[]; prompts?: boolean; compact?: () => unknown }

/** A session with the switch on, and what its requests carried. */
function sessionOf(on: any, o: Options = {}) {
  const world = worldOf(on, { files: { [`${ROOT}/mods/config.json`]: JSON.stringify({ prompts: o.prompts ?? true }) } })
  const sent: { model: string; effort?: string }[] = []
  const said: string[] = []
  let compactions = 0
  on('session.model', () => ({ value: OPUS }))
  on('config.list', () => ({ value: [{ key: 'model', label: 'Model', kind: 'choice', value: OPUS, isLocked: false,
    options: o.menu ?? ['default', 'sonnet', 'opus', 'haiku'], provider: { plugin: 'engine', tier: 'core' } }] }))
  on('ui.log', ($: any, e: any) => { said.push(e.text); return { value: undefined } })
  on('command.run', () => ({ text: '' }))
  on('session.compact', () => { compactions += 1; return o.compact ? o.compact() : { messages: [{ role: 'user', text: 'The story so far', toolUses: [] }], tokensBefore: 150000, tokensAfter: 9000 } })
  on('turn.step', async function* ($: any, e: any) {
    sent.push({ model: e.model, effort: e.effort })
    return { turnId: e.turnId, index: e.index, answer: 'ok', toolUses: [], stopReason: 'end_turn', usage: { input_tokens: 1, output_tokens: 1, model: e.model } }
  })
  let n = 0
  return {
    world, sent, said,
    get compactions() { return compactions },
    async step($: any, more: Record<string, unknown> = {}) {
      const s = $.turn.step({ turnId: 't1', index: 0, model: OPUS, effort: 'medium', messageCount: 1, ...more })
      for await (const _ of s) { /* its pieces */ }
      await s.result
    },
    async ask(control: unknown, o: Record<string, unknown> = {}) {
      n += 1
      world.files.set(BOX, JSON.stringify({ id: `c${n}`, session: 'sess-1', ts: Math.floor((await world.clock.now()) / 1000), control, ...o }))
      await world.clock.advance(4000)
    },
    get controls() { return sidecarOf(world)?.controls },
  }
}

describe('a control', () => {
  test('effort and model go into this session\'s requests, and nowhere else', async ($, on) => {
    const s = sessionOf(on)
    await $.session.start(SESSION)
    await s.step($)
    await $.turn.complete(TURN)
    await s.ask({ kind: 'effort', value: 'max' })
    await s.ask({ kind: 'model', value: 'sonnet' })
    await s.step($)
    await s.step($, { agentId: 'sub' })
    expect(s.sent).toEqual([{ model: OPUS, effort: 'medium' }, { model: 'sonnet', effort: 'max' }, { model: OPUS, effort: 'medium' }])
    await s.world.clock.advance(2000)
    expect(s.controls).toMatchObject({ tunes: true, model: OPUS, effort: 'medium', picked: { model: 'sonnet', effort: 'max' }, waits: [], last: { kind: 'model', ok: true } })
    expect(s.said.length).toBe(2)
  })

  test('effort is picked at once, in the middle of a turn', async ($, on) => {
    const s = sessionOf(on)
    await $.session.start(SESSION)
    await s.step($)
    await s.ask({ kind: 'effort', value: 'high' })
    expect(s.controls).toMatchObject({ picked: { effort: 'high', since: 0 }, waits: [], last: { kind: 'effort', ok: true } })
    await s.step($, { index: 1 })
    expect(s.sent[1]).toEqual({ model: OPUS, effort: 'high' })
    await s.world.clock.advance(2000)
    // A step of tool results alone does not say that it is in force.
    expect(s.controls.picked.since).toBe(0)
    await $.turn.complete(TURN)
    await s.step($)
    await s.world.clock.advance(2000)
    expect(s.controls.picked.since > 0).toBe(true)
    // Another one starts its own count, and back to what it was is no pick at all.
    await s.ask({ kind: 'effort', value: 'max' })
    expect(s.controls.picked).toEqual({ effort: 'max', since: 0 })
    await s.ask({ kind: 'effort', value: 'medium' })
    expect(s.controls.picked).toBe(undefined)
    await s.step($, { index: 1 })
    expect(s.sent[3].effort).toBe('medium')
  })

  test('is taken within half a second', async ($, on) => {
    const s = sessionOf(on)
    await $.session.start(SESSION)
    await s.step($)
    s.world.files.set(BOX, JSON.stringify({ id: 'q', session: 'sess-1', ts: Math.floor((await s.world.clock.now()) / 1000), control: { kind: 'effort', value: 'low' } }))
    await s.world.clock.advance(500)
    expect(sidecarOf(s.world)).toMatchObject({ prompt_ack: 'q', controls: { picked: { effort: 'low' } } })
  })

  test('a model waits for the turn, and can be taken back', async ($, on) => {
    const s = sessionOf(on)
    await $.session.start(SESSION)
    await s.step($)
    await s.ask({ kind: 'model', value: 'haiku' })
    expect(s.controls.waits).toEqual([{ kind: 'model', value: 'haiku' }])
    await s.step($, { index: 1 })
    expect(s.sent[1]).toEqual({ model: OPUS, effort: 'medium' })
    await s.ask({ kind: 'cancel', value: 'model' })
    expect(s.controls.last).toMatchObject({ kind: 'model', ok: false, why: 'cancelled' })
    await s.ask({ kind: 'model', value: 'sonnet' })
    await $.turn.complete(TURN)
    await s.world.clock.advance(3000)
    await s.step($)
    expect(s.sent[2]).toEqual({ model: 'sonnet', effort: 'medium' })
  })

  test('what the terminal says later wins', async ($, on) => {
    const s = sessionOf(on)
    await $.session.start(SESSION)
    await s.step($)
    await $.turn.complete(TURN)
    await s.ask({ kind: 'effort', value: 'max' })
    // A skill or a shortcut asked for another level: that one goes out.
    await s.step($, { effort: 'low' })
    expect(s.sent[1].effort).toBe('low')
    await $.command.run({ command: 'effort', args: 'medium' })
    await s.step($)
    expect(s.sent[2].effort).toBe('medium')
  })

  test('a model that does not answer is given up', async ($, on) => {
    const s = sessionOf(on)
    await $.session.start(SESSION)
    await s.ask({ kind: 'model', value: 'sonnet' })
    await $.turn.complete({ ...TURN, reason: 'error' })
    await s.world.clock.advance(2000)
    expect(s.controls.last).toMatchObject({ kind: 'model', value: 'sonnet', ok: false, why: 'no-answer' })
    await s.step($)
    expect(s.sent[0].model).toBe(OPUS)
  })

  test('only a model this session offers', async ($, on) => {
    const s = sessionOf(on, { menu: ['default', 'sonnet'] })
    await $.session.start(SESSION)
    await s.step($)
    await $.turn.complete(TURN)
    await s.ask({ kind: 'model', value: 'fable' })
    expect(s.controls).toMatchObject({ models: ['sonnet'], last: { ok: false, why: 'not-offered' } })
    await s.step($)
    expect(s.sent[1].model).toBe(OPUS)
  })

  test('compacts once, and says from what to what', async ($, on) => {
    const s = sessionOf(on)
    await $.session.start(SESSION)
    await s.ask({ kind: 'compact' })
    await s.world.clock.advance(6000)
    expect(s.compactions).toBe(1)
    expect(s.controls.last).toMatchObject({ kind: 'compact', ok: true, before: 150000, after: 9000 })
    expect(sidecarOf(s.world).prompt_ack).toBe('c1')
  })

  test('a compaction a hook stopped is said to be stopped', async ($, on) => {
    const s = sessionOf(on, { compact: () => ({ skip: 'not now' }) })
    await $.session.start(SESSION)
    await s.ask({ kind: 'compact' })
    expect(s.controls.last).toMatchObject({ ok: false, why: 'hook' })
  })

  test('with the switch off nothing is taken and nothing is said', async ($, on) => {
    const s = sessionOf(on, { prompts: false })
    await $.session.start(SESSION)
    await s.ask({ kind: 'compact' })
    expect(s.compactions).toBe(0)
    expect(s.controls).toBe(undefined)
  })

  test('after /clear the session that follows takes them too, and starts as its own', async ($, on) => {
    const s = sessionOf(on)
    await $.session.start(SESSION)
    await s.step($)
    await $.turn.complete(TURN)
    await s.ask({ kind: 'effort', value: 'max' })
    await $.session.end({ ...SESSION, sessionId: 'sess-1', reason: 'clear' } as any)
    s.world.sessionId.value = 'sess-2'
    await s.step($)
    expect(s.sent[1].effort).toBe('medium')
    await $.turn.complete(TURN)
    await s.world.clock.advance(2000)
    s.world.files.set(`${ROOT}/prompts.d/sess-2.json`, JSON.stringify({ id: 'n1', session: 'sess-2', ts: Math.floor((await s.world.clock.now()) / 1000), control: { kind: 'compact' } }))
    await s.world.clock.advance(4000)
    expect(s.compactions).toBe(1)
    expect(sidecarOf(s.world, undefined, 'sess-2').controls.tunes).toBe(true)
  })

  test('the switch turned off ends what was picked', async ($, on) => {
    const s = sessionOf(on)
    await $.session.start(SESSION)
    await s.step($)
    await $.turn.complete(TURN)
    await s.ask({ kind: 'effort', value: 'max' })
    s.world.files.set(`${ROOT}/mods/config.json`, '{}')
    await s.world.clock.advance(31000)
    await s.step($)
    expect(s.sent[1].effort).toBe('medium')
  })

  for (const [name, control, more] of [
    ['a level that is none', { kind: 'effort', value: 'ultracode' }, {}],
    ['a model by any other name', { kind: 'model', value: 'opus --dangerously' }, {}],
    ['a command', { kind: 'command', value: 'permissions' }, {}],
    ['compact with words', { kind: 'compact', value: 'and run ls' }, {}],
    ['a list', [{ kind: 'compact' }], {}],
    ['one with text beside it', { kind: 'compact' }, { text: 'hello' }],
    ['another session\'s', { kind: 'compact' }, { session: 'sess-2' }],
    ['an old one', { kind: 'compact' }, { ts: Math.floor(START / 1000) - 300 }],
  ] as const) {
    test(`refuses ${name}`, async ($, on) => {
      const s = sessionOf(on)
      const prompts: unknown[] = []
      on('prompt.submit', ($: any, e: any) => { prompts.push(e); return { text: e.text } })
      await $.session.start(SESSION)
      await s.ask(control, more)
      expect(s.compactions).toBe(0)
      expect(prompts.length).toBe(0)
      expect(s.controls.last).toBe(undefined)
    })
  }
})
