import { describe, expect, test } from 'claude-code/testing'

import { SESSION, START, sidecarOf, worldOf } from './world'

const ROOT = '/Users/me/.agentbar'
const NOW = Math.floor(START / 1000)
const CONFIG = { [`${ROOT}/mods/config.json`]: JSON.stringify({ prompts: true }) }
const inbox = (o: Record<string, unknown> = {}) => ({
  [`${ROOT}/prompts.d/sess-1.json`]: JSON.stringify({ id: 'p1', session: 'sess-1', ts: NOW, text: 'run the tests', ...o }),
})

function submits(on: any) {
  const seen: any[] = []
  on('prompt.submit', ($: any, e: any) => { seen.push(e); return { text: e.text } })
  return seen
}

describe('a prompt from the phone', () => {
  test('is ignored until config.json says prompts', async ($, on) => {
    const world = worldOf(on, { files: inbox() })
    const seen = submits(on)
    await $.session.start(SESSION)
    await world.clock.advance(8000)
    expect(seen.length).toBe(0)
  })

  test('goes in once, and its id comes back in the sidecar', async ($, on) => {
    const world = worldOf(on, { files: { ...CONFIG, ...inbox() } })
    const seen = submits(on)
    await $.session.start(SESSION)
    await world.clock.advance(9000)
    expect(seen.length).toBe(1)
    expect(seen[0].text).toBe('run the tests')
    expect(seen[0].wait, 'into the turn that runs, as one typed here').toBe(false)
    expect(sidecarOf(world).prompt_ack).toBe('p1')
    expect(sidecarOf(world).prompts).toBe(true)
  })

  for (const [name, o] of Object.entries({
    'another session': { session: 'sess-2' },
    'an old one': { ts: NOW - 300 },
    'a shell line': { text: '  !ls' },
    'a slash command': { text: '/permissions' },
    'control characters': { text: 'hi\u001b[2J' },
    'an empty one': { text: '   ' },
  })) {
    test(`refuses ${name}`, async ($, on) => {
      const world = worldOf(on, { files: { ...CONFIG, ...inbox(o) } })
      const seen = submits(on)
      await $.session.start(SESSION)
      await world.clock.advance(6000)
      expect(seen.length).toBe(0)
    })
  }
})
