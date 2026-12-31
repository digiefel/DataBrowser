// Checks that the windows recover when the connection to Julia goes silent without an end, as when a phone
// changes to another network, and when the browser loses the graphics card, against the Julia host
// `features.jl`. Run with `npm test`, or alone.

import { strict as assert } from 'node:assert'
import net from 'node:net'
import { openApp, run } from './app.mjs'

const app = await openApp('features.jl')
const { page, rt, window, until } = app
const select = (...runs) => rt.write('views/tree/output/selection', runs.map(name => `files/north/${name}.run`))
const rows = count => until(() => window('w-table').locator('.rows .row').count(), found => found === count, `the table does not show ${count} items`)

// The page reaches Julia through this proxy. `silence()` makes its present connections pass nothing on and stay open.
const host = new URL(await page.evaluate(() => window.databrowser))
const port = Number(host.port)
const connections = []
const proxy = net.createServer(client => {
  const julia = net.connect(port, '127.0.0.1')
  const connection = { silent: false }
  connections.push(connection)
  for (const [from, to] of [[client, julia], [julia, client]]) {
    from.on('data', data => connection.silent || to.write(data))
    from.on('close', () => connection.silent || to.destroy())
    from.on('error', () => {})
  }
})
await new Promise(resolve => proxy.listen(0, '127.0.0.1', resolve))
host.port = proxy.address().port
const silence = () => connections.forEach(connection => (connection.silent = true))

// The page keeps each graphics card that it asks for, so that the check can take the last one away.
await page.addInitScript(url => {
  window.databrowser = url
  window.cards = []
  const request = GPUAdapter.prototype.requestDevice
  GPUAdapter.prototype.requestDevice = async function (options) {
    const card = await request.call(this, options)
    window.cards.push(card)
    return card
  }
}, String(host))
await page.reload()

const canvas = window('w-plot').locator('canvas')
// The picture of the plot, once two in a row are the same and differ from `before`.
const picture = async (before = '') => {
  await canvas.waitFor({ timeout: 40000 })
  let last = ''
  return until(async () => {
    const png = await canvas.screenshot().then(bytes => bytes.toString('base64'), () => '')
    const still = png !== '' && png === last && png !== before
    last = png
    return still ? png : ''
  }, png => png !== '', 'the plot did not change').catch(() => assert.fail('the plot did not change'))
}
await picture()
// The browser reports that the page has no icon.
app.errors.length = 0

await run(app, {
  'a connection that goes silent': async () => {
    await select('run 1')
    await rows(1)
    silence()
    // The browser tells the page that the device has a network again.
    await page.evaluate(() => dispatchEvent(new Event('online')))
    await select('run 1', 'run 2')
    await rows(2)
    assert.equal(await page.locator('body.no-answer').count(), 0)
  },

  'a lost graphics card': async () => {
    // Without items, the window has no plot, so the next picture is not one of the plot from before.
    await select()
    await canvas.waitFor({ state: 'detached' })
    await select('run 1')
    const one = await picture()
    await page.evaluate(() => cards.at(-1).destroy())
    // The figure comes back on another card, and follows the selection.
    await until(() => page.evaluate(() => cards.length), count => count > 1, 'the page asked for no other graphics card')
    await select('run 1', 'run 2')
    await picture(one)
  },
})
