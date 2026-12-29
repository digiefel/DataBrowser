// Checks that `src/state.ts` keeps the states of a view the same in two windows and the workspace, whose
// messages take time, as from a phone. It needs no browser and no Julia. Run with `npm test`.

import assert from 'node:assert/strict'
import { createServer } from 'vite'
import { setTimeout as wait } from 'node:timers/promises'

const vite = await createServer({ logLevel: 'error', server: { middlewareMode: true }, appType: 'custom' })
const { withState } = await vite.ssrLoadModule('/src/state.ts')

// A workspace with one state, `width`, that refuses negative values. Each message to it or from it takes 20 ms.
let width = 100
const subscribers = []
const ws = {
  subscribe: (_, f) => (subscribers.push(f), wait(20).then(f), () => {}),
  read: () => wait(20).then(() => ({ kind: 'scalar', value: width })).then(async reply => (await wait(20), reply)),
  write: async (_, value) => {
    await wait(20)
    if (value >= 0) {
      width = value
      for (const f of subscribers) wait(20).then(f)
    }
    await wait(20)
    return value < 0 ? 'a width is positive' : undefined
  },
}
const window = () => {
  const view = withState(ws, { id: 'table', addresses: { width: 'views/table/state/width' } })
  const shown = []
  view.follow(['width'], () => shown.push(view.state.width))
  return { view, shown }
}
const [phone, computer] = [window(), window()]
await wait(200)
assert.deepEqual([phone.shown, computer.shown], [[100], [100]])

// The phone shows each width once and never goes back, although the workspace answers late. The computer ends with the same width.
const widths = Array.from({ length: 30 }, (_, i) => 101 + i)
for (const width of widths) phone.view.write({ width }), await wait(7)
await wait(200)
assert.deepEqual(phone.shown, [100, ...widths])
assert.equal(computer.view.state.width, 130)
assert.deepEqual(computer.shown, computer.shown.toSorted((a, b) => a - b))

// When both write at once, both end with what the workspace has.
phone.view.write({ width: 200 })
computer.view.write({ width: 300 })
await wait(300)
assert.deepEqual([phone.view.state.width, computer.view.state.width], [width, width])

// A width that the workspace refuses goes back.
phone.view.write({ width: -1 })
await wait(300)
assert.equal(phone.view.state.width, width)

// A renderer that follows a piece of the output gets the entries that it shows, again when they change, and others when it asks for them.
const counts = [5, 6, 7, 8]
const changed = []
const asked = {
  subscribe: (address, f) => (assert.equal(address, 'views/bars/output/counts'), changed.push(f), f(), () => {}),
  read: async (_, { range: [first, last] }) => ({ kind: 'array', values: counts.slice(first, last) }),
}
const drawn = []
const show = withState(asked, { id: 'bars', output: 'views/bars/output', addresses: {} }).follow('output/counts', shown => drawn.push(shown), { from: 1, to: 2 })
await wait(20)
show({ from: 3, to: 4 })
await wait(20)
counts[3] = 9
for (const f of changed) f()
await wait(20)
assert.deepEqual(drawn, [[5, 6], [7, 8], [7, 9]])

await vite.close()
console.log('ok')
