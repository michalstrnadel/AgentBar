import { describe, expect, test } from 'claude-code/testing'

import { SESSION, START, rowOf, sidecarOf, worldOf } from './world'
import { VERSION } from '../hooks/register.js'

const S0 = Math.floor(START / 1000)

const check = (tool: string, input: Record<string, unknown>, id: string) =>
  ({ tool, input, tool_use_id: id }) as never

// A mod seated beneath the one under test (the `append` tier is inside `user`).
const beneath = (register: (on: any) => void) =>
  ({ name: 'beneath', tier: 'append', register: register as never }) as const

const end = (id = 'sess-1') =>
  ({ reason: 'other', sessionId: id, resume: { id } }) as never

const turn = (agentId?: string) =>
  ({ answer: '', durationMs: 1, isAborted: false, turnId: 't', reason: 'answer', ...(agentId ? { agentId } : {}) }) as never

const spawn = (background: boolean) =>
  ({
    tool_use_id: 'toolu_agent', prompt: 'p', description: 'd', subagentType: 'general-purpose',
    provider: { plugin: 'engine', tier: 'core' }, parentModel: 'haiku', background, fork: false,
  }) as never

describe('every hook hands back what was beneath it', () => {
  for (const verdict of [
    { decision: 'allow', rule: 'Bash(git status:*)' },
    { decision: 'allow' },
    { decision: 'ask', reason: 'touch needs approval' },
    { decision: 'deny', rule: 'Bash(rm:*)', reason: 'Permission to use Bash with command rm x has been denied.' },
    { decision: 'allow', hook: 'PreToolUse' },
    { decision: 'deny', reason: 'a later mod said no' },
  ] as const) {
    test(`tool.check ${JSON.stringify(verdict)}`, async ($, on) => {
      worldOf(on)
      on('tool.check', () => ({ ...verdict }) as never)
      await $.session.start(SESSION)
      expect(await $.tool.check(check('Bash', { command: 'x' }, 'toolu_1'))).toEqual(verdict)
    })
  }

  test('tool.call: a later hook refusing is returned as it refused', async ($, on) => {
    worldOf(on)
    on('tool.call', () => ({ deny: 'held by another mod' }))
    await $.session.start(SESSION)
    expect(await $.tool.call({ tool: 'Bash', command: 'rm -rf build', tool_use_id: 'toolu_9' } as never))
      .toEqual({ deny: 'held by another mod' })
  })

  test('tool.call: a result is returned as it came', async ($, on) => {
    worldOf(on)
    on('tool.call', () => ({ result: 'ok', text: 'ok' }) as never)
    await $.session.start(SESSION)
    expect(await $.tool.call({ tool: 'Bash', command: 'ls', tool_use_id: 'toolu_8' } as never))
      .toMatchObject({ result: 'ok' })
  })

  test('agent.spawn and session.start hand back what beneath answered', async ($, on) => {
    worldOf(on)
    on('agent.spawn', () => ({ model: 'haiku', agentId: 'a1' }))
    expect(await $.session.start(SESSION)).toEqual({ cwd: SESSION.cwd })
    expect(await $.agent.spawn(spawn(true))).toEqual({ model: 'haiku', agentId: 'a1' })
  })
})

describe('what a decision row says', () => {
  test('a rule allow, written a second later under the session id', async ($, on) => {
    const world = worldOf(on)
    on('tool.check', () => ({ decision: 'allow', rule: 'Bash(git status:*)' }))
    await $.session.start(SESSION)
    await world.clock.advance(1000)
    const before = world.writes.length
    await $.tool.check(check('Bash', { command: 'git status --short', description: 'Status', timeout: 5 }, 'toolu_1'))
    expect(world.writes.length, 'debounced: nothing yet').toBe(before)
    await world.clock.advance(1000)
    const file = sidecarOf(world)
    expect(file).toMatchObject({
      v: 1, agent: 'claude', session_id: 'sess-1', mod: VERSION, cwd: '/work/api', ended: false,
      context: { window: 200000 }, rate_limits: [], subagents: 0,
    })
    expect(file.decisions).toEqual([{
      id: 'toolu_1', ts: S0 + 1, tool: 'Bash',
      input: { command: 'git status --short', description: 'Status' },
      verdict: 'allow', by: 'rule', rule: 'Bash(git status:*)', reason: '',
    }])
  })

  test('attribution: rule, mode, hook by name, hook by reason', async ($, on) => {
    const world = worldOf(on)
    const answers: Record<string, unknown> = {
      t_rule: { decision: 'deny', rule: 'Bash(rm:*)', reason: 'Permission to use Bash with command rm x has been denied.' },
      t_mode: { decision: 'allow' },
      t_hook: { decision: 'allow', hook: 'PreToolUse' },
      t_mod: { decision: 'deny', reason: 'sec policy: no curl here' },
    }
    on('tool.check', ($, e) => answers[e.tool_use_id ?? ''] as never)
    await $.session.start(SESSION)
    for (const id of Object.keys(answers)) await $.tool.check(check('Bash', { command: id }, id))
    await world.clock.advance(1000)
    const rows = sidecarOf(world).decisions.map((d: any) => [d.id, d.verdict, d.by, d.rule, d.reason])
    expect(rows).toEqual([
      ['t_rule', 'deny', 'rule', 'Bash(rm:*)', 'Permission to use Bash with command rm x has been denied.'],
      ['t_mode', 'allow', 'mode', '', ''],
      ['t_hook', 'allow', 'hook', '', ''],
      ['t_mod', 'deny', 'hook', '', 'sec policy: no curl here'],
    ])
  })

  test('an ask is never written, nor the deny that the prompt then returns', async ($, on) => {
    const world = worldOf(on)
    on('tool.check', () => ({ decision: 'ask', reason: 'needs approval' }))
    on('tool.call', () => ({ deny: 'the user said no' }))
    await $.session.start(SESSION)
    await $.tool.check(check('Bash', { command: 'touch x' }, 'toolu_ask'))
    await $.tool.call({ tool: 'Bash', command: 'touch x', tool_use_id: 'toolu_ask' } as never)
    await world.clock.advance(1000)
    expect(sidecarOf(world).decisions).toEqual([])
  })

  test('read-only tools are left out, in tool.check and tool.call alike', async ($, on) => {
    const world = worldOf(on)
    on('tool.check', () => ({ decision: 'allow' }))
    on('tool.call', () => ({ deny: 'nope' }))
    await $.session.start(SESSION)
    const quiet = ['Read', 'Glob', 'Grep', 'LS', 'TodoWrite', 'NotebookRead', 'WebSearch', 'ToolSearch', 'BashOutput']
    for (const [i, tool] of quiet.entries()) {
      await $.tool.check(check(tool, { file_path: '/x' }, `r${i}`))
      await $.tool.call({ tool, file_path: '/x', tool_use_id: `c${i}` } as never)
    }
    await $.tool.check(check('Edit', { file_path: '/x' }, 'e1'))
    await world.clock.advance(1000)
    expect(sidecarOf(world).decisions.map((d: any) => d.tool)).toEqual(['Edit'])
  })

  test('a query ($.tool.check with no call id) is not a decision', async ($, on) => {
    const world = worldOf(on)
    on('tool.check', () => ({ decision: 'allow', rule: 'Bash(ls:*)' }))
    await $.session.start(SESSION)
    await $.tool.check({ tool: 'Bash', input: { command: 'ls' } } as never)
    await world.clock.advance(1000)
    expect(sidecarOf(world).decisions).toEqual([])
  })

  test('a path under another name is kept as file_path, as the shape reads it', async ($, on) => {
    const world = worldOf(on)
    on('tool.check', () => ({ decision: 'deny', reason: 'no' }))
    await $.session.start(SESSION)
    await $.tool.check(check('mcp__fs__write_file', { path: '/w/p/src/a.ts', content: 'never kept' }, 'toolu_p1'))
    await $.tool.check(check('NotebookEdit', { notebook_path: '/w/p/n.ipynb' }, 'toolu_p2'))
    await $.tool.check(check('mcp__fs__move', { file_path: '', path: '/w/p/b' }, 'toolu_p3'))
    await $.tool.check(check('mcp__x__y', { path: 7 }, 'toolu_p4'))
    await world.clock.advance(1000)
    const rows = sidecarOf(world).decisions
    expect(rows.map((r: { input: Record<string, string> }) => r.input.file_path))
      .toEqual(['/w/p/src/a.ts', '/w/p/n.ipynb', '/w/p/b', undefined])
    expect(Object.keys(rows[0].input)).toEqual(['file_path'])
  })

  test('input keeps four fields, each capped at 2 KB of UTF-8; reason at 300 characters', async ($, on) => {
    const world = worldOf(on)
    on('tool.check', () => ({ decision: 'deny', reason: 'r'.repeat(500) }))
    await $.session.start(SESSION)
    await $.tool.check(check('WebFetch', {
      command: 'a'.repeat(5000),
      file_path: 'é'.repeat(2000),           // 2 bytes each
      url: '😀'.repeat(1000),                 // 4 bytes each, a surrogate pair
      description: 'short',
      content: 'never kept',
      prompt: 'never kept',
    }, 'toolu_big'))
    await world.clock.advance(1000)
    const row = sidecarOf(world).decisions[0]
    expect(Object.keys(row.input).sort()).toEqual(['command', 'description', 'file_path', 'url'])
    expect(row.input.command).toHaveLength(2048)
    expect(row.input.file_path).toBe('é'.repeat(1024))
    expect(row.input.url).toBe('😀'.repeat(512))
    expect(row.reason).toHaveLength(300)
  })

  test('the ring keeps the newest 200', async ($, on) => {
    const world = worldOf(on)
    on('tool.check', () => ({ decision: 'allow' }))
    await $.session.start(SESSION)
    for (let i = 0; i < 205; i++) await $.tool.check(check('Bash', { command: `c${i}` }, `id${i}`))
    await world.clock.advance(1000)
    const ids = sidecarOf(world).decisions.map((d: any) => d.id)
    expect(ids).toHaveLength(200)
    expect(ids[0]).toBe('id5')
    expect(ids[199]).toBe('id204')
  })

  // Another mod beneath this one is an inline plugin in the `append` tier: since
  // 2.1.330 the kit raises PreToolUse and tool.check beneath every plugin's
  // tool.call hook and above the test's own, so a test hook stands for the engine
  // after the check, not for a mod that answers before it — as in a session.
  test('a deny from a hook beneath tool.call is written as by: hook', { plugins: [beneath((on) => {
    on('tool.call', () => ({ deny: `Blast Radius held this command: ${'x'.repeat(400)}` }))
  })] }, async ($, on) => {
    const world = worldOf(on)
    await $.session.start(SESSION)
    await $.tool.call({ tool: 'Bash', command: 'rm -rf build', description: 'Clean', tool_use_id: 'toolu_held' } as never)
    await world.clock.advance(1000)
    const [row] = sidecarOf(world).decisions
    expect(row).toMatchObject({
      id: 'toolu_held', tool: 'Bash', input: { command: 'rm -rf build', description: 'Clean' },
      verdict: 'deny', by: 'hook', rule: '',
    })
    expect(row.reason.startsWith('Blast Radius held this command')).toBe(true)
    expect(row.reason).toHaveLength(300)
  })

  // tool.check sees an ask before the mode settles it; tool.call sees what came of
  // it. Run with no prompt ever reaching the person (their row never waited) is
  // auto mode's classifier — and only when the row is there to say so.
  const own = (state: string) => ['/Users/me/.agentbar/state.d/sess-1.json',
    rowOf({ agent: 'claude', state, sessionId: 'sess-1' })] as const
  const askThenRun = async ($: any, on: any, files: Record<string, string>, result: unknown,
                            during?: (w: any) => void) => {
    const world = worldOf(on, { files })
    on('tool.check', () => ({ decision: 'ask', reason: 'mkdir needs approval' }))
    // The kit asks the call's own tool.check again inside $.tool.call, as a
    // background subagent's loop does, and no person can answer it there: the
    // mode settling the ask is a PermissionRequest hook allowing it.
    on('classic.PermissionRequest', () => ({ decision: { behavior: 'allow' } }) as never)
    on('tool.call', () => { during?.(world); return result })
    await $.session.start(SESSION)
    await $.tool.check(check('Bash', { command: 'mkdir out' }, 'toolu_auto'))
    const r = await $.tool.call({ tool: 'Bash', command: 'mkdir out', tool_use_id: 'toolu_auto' } as never)
    await world.clock.advance(1000)
    return { world, r }
  }

  test('an ask that ran with nobody prompted is written as by: auto', async ($, on) => {
    const { world, r } = await askThenRun($, on, Object.fromEntries([own('tool')]), { result: 'ok' })
    expect(r).toEqual({ result: 'ok' })
    expect(sidecarOf(world).decisions).toMatchObject([
      { id: 'toolu_auto', tool: 'Bash', input: { command: 'mkdir out' }, verdict: 'allow', by: 'auto', rule: '' },
    ])
  })

  const MARK = '/Users/me/.agentbar/mods.d/.prompted-sess-1'

  test('an ask the person was prompted for is not auto mode', async ($, on) => {
    const { world } = await askThenRun($, on, Object.fromEntries([own('tool')]), { result: 'ok' },
      (w) => { w.files.set(MARK, String(START)) })
    expect(sidecarOf(world).decisions).toEqual([])
  })

  test('a prompt marked before this ask does not count for it', async ($, on) => {
    const { world } = await askThenRun($, on,
      { ...Object.fromEntries([own('tool')]), [MARK]: String(START - 60_000) }, { result: 'ok' })
    expect(sidecarOf(world).decisions.map((d: any) => d.by)).toEqual(['auto'])
  })

  test('without AgentBar\'s hooks there is no row, and nothing is guessed', async ($, on) => {
    const { world } = await askThenRun($, on, {}, { result: 'ok' })
    expect(sidecarOf(world).decisions).toEqual([])
  })

  test('an error result is not written: a refusal and a failure look alike', async ($, on) => {
    const { world } = await askThenRun($, on, Object.fromEntries([own('tool')]), { result: 'no', isError: true })
    expect(sidecarOf(world).decisions).toEqual([])
  })

  // A mod beneath this one holding a command in its own pane: tool.call began and
  // tool.check never came. That is a wait on the person, reported as `held`.
  // An inline plugin is loaded on its own, closures and all, so the hold lets go
  // on the mocked clock rather than on a function the test keeps.
  test('a call held before tool.check is reported as held, and cleared when it ends', { plugins: [beneath((on) => {
    on('tool.call', ($: any) => new Promise(res => {
      $.clock.after(10_000, () => res({ deny: 'Blast Radius held this command' }))
    }) as never)
  })] }, async ($, on) => {
    const world = worldOf(on)
    await $.session.start(SESSION)
    const call = $.tool.call({ tool: 'Bash', command: 'rm -r build', tool_use_id: 'toolu_held2' } as never)
    await world.clock.advance(2000)
    expect(sidecarOf(world).held).toBeUndefined()
    await world.clock.advance(2000)
    expect(sidecarOf(world).held).toEqual({ tool: 'Bash', input: { command: 'rm -r build' }, since: S0 })
    await world.clock.advance(6000)
    await call
    await world.clock.advance(1000)
    expect(sidecarOf(world).held).toBeUndefined()
  })

  test('a call that reaches tool.check in time is never held', async ($, on) => {
    const world = worldOf(on)
    let release: (v: unknown) => void = () => {}
    on('tool.check', () => ({ decision: 'ask' }))
    on('tool.call', () => new Promise(res => { release = res }))
    await $.session.start(SESSION)
    const call = $.tool.call({ tool: 'Bash', command: 'make', tool_use_id: 'toolu_slow' } as never)
    await $.tool.check(check('Bash', { command: 'make' }, 'toolu_slow'))
    await world.clock.advance(5000)
    expect(sidecarOf(world).held).toBeUndefined()
    release({ result: 'ok' })
    await call
  })

  test('a call already decided in tool.check is not written twice', async ($, on) => {
    const world = worldOf(on)
    on('tool.check', () => ({ decision: 'deny', rule: 'Bash(rm:*)', reason: 'denied' }))
    on('tool.call', () => ({ deny: 'denied' }))
    await $.session.start(SESSION)
    await $.tool.check(check('Bash', { command: 'rm x' }, 'toolu_r'))
    await $.tool.call({ tool: 'Bash', command: 'rm x', tool_use_id: 'toolu_r' } as never)
    await world.clock.advance(1000)
    expect(sidecarOf(world).decisions.map((d: any) => d.by)).toEqual(['rule'])
  })
})

describe('what Claude Code measures', () => {
  test('usage lands snake_case, and a missing figure is left out, never zeroed', async ($, on) => {
    const world = worldOf(on)
    await $.session.start(SESSION)
    await world.clock.advance(1000)
    expect(sidecarOf(world).context).toEqual({ window: 200000 })
    expect(sidecarOf(world).rate_limits).toEqual([])

    await $.session.measure({
      context: { tokens: 31310, window: 200000, percent: 16 },
      rateLimits: [
        { kind: 'five_hour', percentUsed: 62, resetsAt: '2026-10-04T23:00:00.000Z' },
        { kind: 'seven_day', percentUsed: 28 },
        { kind: 'weird' },
      ],
      cost: { usd: 0.01 },
      changed: ['context', 'rateLimits'],
    } as never)
    await world.clock.advance(1000)
    const file = sidecarOf(world)
    expect(file.context).toEqual({ percent: 16, tokens: 31310, window: 200000 })
    expect(file.rate_limits).toEqual([
      { kind: 'five_hour', percent_used: 62, resets_at: '2026-10-04T23:00:00.000Z' },
      { kind: 'seven_day', percent_used: 28 },
    ])
    expect(JSON.stringify(file)).not.toContain('percentUsed')
  })

  test('limits seen at the start are not reported again as new; the next answer is', async ($, on) => {
    const old = [{ kind: 'seven_day', percentUsed: 32 }]
    const context = { tokens: 77181, window: 1000000, percent: 8 }
    const world = worldOf(on, { usage: { context, rateLimits: old } })
    const measure = (tokens: number, percentUsed: number) => $.session.measure({
      context: { ...context, tokens }, rateLimits: [{ kind: 'seven_day', percentUsed }], changed: ['context', 'rateLimits'],
    } as never)
    await $.session.start(SESSION)
    await measure(77181, 32)
    await world.clock.advance(1000)
    expect(sidecarOf(world).rate_limits).toEqual([])
    expect(sidecarOf(world).limits_at).toBe(undefined)

    await measure(78000, 64)
    await world.clock.advance(1000)
    const said = sidecarOf(world)
    expect(said.rate_limits).toEqual([{ kind: 'seven_day', percent_used: 64 }])
    expect(said.limits_at).toBe(S0 + 1)
    // Written again later for another reason: the limits are as old as they were.
    await measure(78000, 64)
    await world.clock.advance(60000)
    expect(sidecarOf(world).limits_at).toBe(S0 + 1)
  })

  test('the share is of the window Claude Code compacts at, as its status line says it', async ($, on) => {
    const usage = { context: { window: 1000000, breakdown: { rawMaxTokens: 400000, isAutoCompactEnabled: true } }, rateLimits: [] }
    const world = worldOf(on, { usage })
    await $.session.start(SESSION)
    const measure = (context: unknown) => $.session.measure({ context, rateLimits: [], changed: ['context'] } as never)
    await measure({ tokens: 229173, window: 1000000, percent: 23 })
    await world.clock.advance(1000)
    expect(sidecarOf(world).context).toEqual({ percent: 57, tokens: 229173, window: 1000000, limit: 400000 })
    // Past it, for the moment before it is compacted.
    await measure({ tokens: 410000, window: 1000000, percent: 41 })
    await world.clock.advance(1000)
    expect(sidecarOf(world).context.percent).toBe(100)
    // Another model, or a setting changed: asked again.
    usage.context = { window: 200000, breakdown: { rawMaxTokens: 200000, isAutoCompactEnabled: true } }
    await measure({ tokens: 50000, window: 200000, percent: 25 })
    await world.clock.advance(1000)
    expect(sidecarOf(world).context).toEqual({ percent: 25, tokens: 50000, window: 200000 })
    usage.context = { window: 200000, breakdown: { rawMaxTokens: 100000, isAutoCompactEnabled: true } }
    await world.clock.advance(300000)
    await measure({ tokens: 50000, window: 200000, percent: 25 })
    await world.clock.advance(1000)
    expect(sidecarOf(world).context).toEqual({ percent: 50, tokens: 50000, window: 200000, limit: 100000 })
  })

  test('with compaction switched off the share is of the whole window', async ($, on) => {
    const world = worldOf(on, { usage: { context: { window: 1000000, breakdown: { rawMaxTokens: 400000, isAutoCompactEnabled: false } }, rateLimits: [] } })
    await $.session.start(SESSION)
    await $.session.measure({ context: { tokens: 230000, window: 1000000, percent: 23 }, rateLimits: [], changed: ['context'] } as never)
    await world.clock.advance(1000)
    expect(sidecarOf(world).context).toEqual({ percent: 23, tokens: 230000, window: 1000000 })
  })

  test('a measure without tokens keeps the window alone', async ($, on) => {
    const world = worldOf(on, { usage: { context: { window: 0 }, rateLimits: [] } })
    await $.session.start(SESSION)
    await $.session.measure({ context: { window: 1000000 }, rateLimits: [], changed: ['context'] } as never)
    await world.clock.advance(1000)
    expect(sidecarOf(world).context).toEqual({ window: 1000000 })
  })

  test('subagents: counted from spawn to their turn.complete, never below zero', async ($, on) => {
    const world = worldOf(on)
    let next = 0
    on('agent.spawn', () => ({ model: 'haiku', agentId: `a${++next}` }))
    await $.session.start(SESSION)

    await $.agent.spawn(spawn(true))
    await $.agent.spawn(spawn(false))
    await world.clock.advance(1000)
    expect(sidecarOf(world).subagents).toBe(2)

    await $.turn.complete(turn('a1'))
    await $.turn.complete(turn('a1'))            // twice: no double count
    await $.turn.complete(turn('nobody'))        // unknown: no effect
    await world.clock.advance(1000)
    expect(sidecarOf(world).subagents).toBe(1)

    await $.turn.complete(turn())                // main turn ends: the foreground one cannot outlive it
    await world.clock.advance(1000)
    expect(sidecarOf(world).subagents).toBe(0)
  })

  test('a subagent that finishes before its spawn resolves is never counted', async ($, on) => {
    const world = worldOf(on)
    on('agent.spawn', () => ({ model: 'haiku', agentId: 'quick' }))
    await $.session.start(SESSION)
    // Its turn.complete arrives first: the spawn's result is read only after it.
    await $.turn.complete(turn('quick'))
    await $.agent.spawn(spawn(false))
    await world.clock.advance(1000)
    expect(sidecarOf(world).subagents).toBe(0)
  })
})

describe('what the subagents and the session are', () => {
  test('each running subagent says its kind, its task in a few words, model and since when', async ($, on) => {
    const world = worldOf(on)
    on('agent.spawn', () => ({ model: 'claude-haiku-5-5', agentId: 'a1' }))
    await $.session.start(SESSION)
    await $.agent.spawn({ ...(spawn(true) as object), description: 'list files', subagentType: 'Explore' } as never)
    await world.clock.advance(1000)
    expect(sidecarOf(world).agents).toEqual([
      { type: 'Explore', what: 'list files', model: 'claude-haiku-5-5', background: true, since: S0 },
    ])
    await $.turn.complete(turn('a1'))
    await world.clock.advance(1000)
    expect(sidecarOf(world).agents).toBeUndefined()
  })

  test('a subagent turn that errors or is aborted is counted as failed', async ($, on) => {
    const world = worldOf(on)
    let next = 0
    on('agent.spawn', () => ({ model: 'haiku', agentId: `a${++next}` }))
    await $.session.start(SESSION)
    await $.agent.spawn(spawn(true))
    await $.agent.spawn(spawn(true))
    await $.turn.complete({ ...(turn('a1') as object), reason: 'error' } as never)
    await $.turn.complete(turn('a2'))
    await world.clock.advance(1000)
    expect(sidecarOf(world).failed_agents).toBe(1)
  })

  test('what the session has cost, when Claude Code keeps a ledger; absent otherwise', async ($, on) => {
    const world = worldOf(on)
    await $.session.start(SESSION)
    await $.session.measure({ context: { window: 2 }, rateLimits: [], changed: ['context'] } as never)
    await world.clock.advance(1000)
    expect(sidecarOf(world).cost_usd).toBeUndefined()
    await $.session.measure({ context: { window: 2 }, rateLimits: [], cost: { usd: 0.010682615 }, changed: ['cost'] } as never)
    await world.clock.advance(1000)
    expect(sidecarOf(world).cost_usd).toBe(0.0107)
  })
})

describe('when the file is written', () => {
  test('changes inside a second share one write; the last change always lands', async ($, on) => {
    const world = worldOf(on)
    on('tool.check', () => ({ decision: 'allow' }))
    await $.session.start(SESSION)
    await world.clock.advance(1000)
    const before = world.writes.length
    for (let i = 0; i < 5; i++) {
      await $.tool.check(check('Bash', { command: `c${i}` }, `id${i}`))
      await world.clock.advance(100)
    }
    await world.clock.advance(1000)
    expect(world.writes.length - before).toBe(1)
    expect(sidecarOf(world).decisions).toHaveLength(5)

    await $.tool.check(check('Bash', { command: 'late' }, 'late'))
    await world.clock.advance(1000)
    expect(world.writes.length - before).toBe(2)
    expect(sidecarOf(world).decisions.at(-1).id).toBe('late')
  })

  // Claude Code 2.1.334 fixed a plugin's SessionStart being skipped when the plugin
  // loaded late, and said a mod on that event can now hear it twice.
  test('session.start heard twice is one session: nothing lost, one write a second', async ($, on) => {
    const world = worldOf(on)
    on('tool.check', () => ({ decision: 'allow' }))
    await $.session.start(SESSION)
    await $.tool.check(check('Bash', { command: 'make' }, 'toolu_1'))
    await $.session.start(SESSION)
    await world.clock.advance(1000)
    const before = world.writes.length
    await $.tool.check(check('Bash', { command: 'test' }, 'toolu_2'))
    await world.clock.advance(1000)
    expect(world.writes.length - before).toBe(1)
    const file = sidecarOf(world)
    expect(file.ended).toBe(false)
    expect(file.decisions.map((d: any) => d.id)).toEqual(['toolu_1', 'toolu_2'])
  })

  test('session.end writes ended: true at once, and nothing after it', async ($, on) => {
    const world = worldOf(on)
    on('tool.check', () => ({ decision: 'allow' }))
    await $.session.start(SESSION)
    await $.tool.check(check('Bash', { command: 'make' }, 'toolu_1'))
    await $.session.end(end())
    const file = sidecarOf(world)
    expect(file.ended).toBe(true)
    expect(file.decisions.map((d: any) => d.id)).toEqual(['toolu_1'])
    const after = world.writes.length
    await world.clock.advance(5000)
    expect(world.writes.length, 'the pending debounce was cancelled').toBe(after)
  })

  test('an event straggling in after the end never un-ends the file', async ($, on) => {
    const world = worldOf(on)
    on('tool.check', () => ({ decision: 'allow' }))
    await $.session.start(SESSION)
    await $.tool.check(check('Bash', { command: 'make' }, 'toolu_1'))
    await $.session.end(end())
    const final = world.files.get('/Users/me/.agentbar/mods.d/sess-1.json')
    await $.tool.check(check('Bash', { command: 'late' }, 'toolu_late'))
    await $.session.measure({ context: { tokens: 1, window: 2, percent: 50 }, rateLimits: [], changed: ['context'] } as never)
    await world.clock.advance(3000)
    expect(world.files.get('/Users/me/.agentbar/mods.d/sess-1.json')).toBe(final)
  })

  test('after /clear the next session writes its own file', async ($, on) => {
    const world = worldOf(on)
    on('tool.check', () => ({ decision: 'allow' }))
    await $.session.start(SESSION)
    await $.tool.check(check('Bash', { command: 'one' }, 'toolu_1'))
    await $.session.end(end('sess-1'))
    world.sessionId.value = 'sess-2'
    await $.tool.check(check('Bash', { command: 'two' }, 'toolu_2'))
    await world.clock.advance(1000)
    expect(sidecarOf(world, undefined, 'sess-1').ended).toBe(true)
    const second = sidecarOf(world, undefined, 'sess-2')
    expect(second.ended).toBe(false)
    expect(second.decisions.map((d: any) => d.id)).toEqual(['toolu_2'])
  })

  for (const [home, root] of [
    ['/tmp/ab-test///', '/tmp/ab-test'],
    ['/tmp/ab-test', '/tmp/ab-test'],
    ['relative/dir', '/Users/me/.agentbar'],
    ['', '/Users/me/.agentbar'],
  ] as const) {
    test(`AGENTBAR_HOME=${JSON.stringify(home)} writes under ${root}`, async ($, on) => {
      const world = worldOf(on, { env: { HOME: '/Users/me', AGENTBAR_HOME: home } })
      await $.session.start(SESSION)
      await world.clock.advance(1000)
      expect(world.writes.map(w => w.path)).toEqual([`${root}/mods.d/sess-1.json`])
    })
  }

  test('a filesystem that refuses every write breaks nothing', async ($, on) => {
    const world = worldOf(on)
    world.failWrites.value = true
    on('tool.check', () => ({ decision: 'allow', rule: 'Bash(make:*)' }))
    on('tool.call', () => ({ deny: 'held' }))
    expect(await $.session.start(SESSION)).toEqual({ cwd: SESSION.cwd })
    expect(await $.tool.check(check('Bash', { command: 'make' }, 'toolu_1'))).toEqual({ decision: 'allow', rule: 'Bash(make:*)' })
    expect(await $.tool.call({ tool: 'Bash', command: 'rm', tool_use_id: 'toolu_2' } as never)).toEqual({ deny: 'held' })
    await world.clock.advance(3000)
    expect(await $.session.end(end())).toEqual({ sessionId: 'sess-1' })
    expect(world.writes).toEqual([])
  })

  test('a session that cannot say who it is answers everything as if the mod were absent', async ($, on) => {
    const world = worldOf(on, { sessionId: '' })
    on('tool.check', () => ({ decision: 'allow' }))
    expect(await $.session.start(SESSION)).toEqual({ cwd: SESSION.cwd })
    expect(await $.tool.check(check('Bash', { command: 'x' }, 't'))).toEqual({ decision: 'allow' })
    await world.clock.advance(2000)
    expect(world.writes).toEqual([])
  })
})
