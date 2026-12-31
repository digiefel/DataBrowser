// Checks two clients that show one plot in windows of different sizes, against the Julia host `features.jl`: the plot has the size of the window that the user
// works in, and the other window scales it. Run with `npm test`.

import { strict as assert } from 'node:assert'
import { openApp, run } from './app.mjs'

const app = await openApp('features.jl')
const { page, rt, until, value } = app

const second = await page.context().browser().newPage({ viewport: { width: 700, height: 500 }, colorScheme: 'light' })
second.setDefaultTimeout(40000)
second.on('pageerror', error => app.errors.push(String(error)))

const plot = client => client.locator('db-window[data-id="w-plot"] .sized')
// The size of the window, that of the figure in it, and the place of the figure on the screen, once the figure is there.
const sizes = async client => {
  await client.locator('db-window[data-id="w-plot"] .sized canvas').waitFor({ timeout: 40000 })
  return plot(client).evaluate(el => {
    const [canvas, window] = [el.querySelector('canvas'), el.getBoundingClientRect()]
    const { left, top, right, bottom } = canvas.getBoundingClientRect()
    return { window: [el.clientWidth, el.clientHeight], figure: [canvas.clientWidth, canvas.clientHeight], isInside: left >= window.left - 1 && top >= window.top - 1 && right <= window.right + 1 && bottom <= window.bottom + 1 }
  })
}
const size = async () => [...(await value('views/plot/state/size'))].map(Number)
const limits = () => value('views/plot/state/limits')
// Wait until the plot has the size of the window of `client`, in all windows. That window can still be on its way to a new size, so each look reads it again.
const hasSizeOf = client =>
  until(
    async () => ({ size: await size(), window: (await sizes(client)).window, shown: [await sizes(page), await sizes(second)] }),
    ({ size, window, shown }) => String(size) === String(window) && shown.every(({ figure, isInside }) => String(figure) === String(window) && isInside),
    'a window does not show the plot at the size of the window in use',
  )
// Give the client another size, and wait until its window with the plot has another one too.
const resize = async (client, viewport) => {
  const { window: before } = await sizes(client)
  await client.setViewportSize(viewport)
  await until(() => sizes(client), ({ window }) => String(window) !== String(before), 'the window keeps its size')
}
// Drag a rectangle over the plot, which zooms an axis to it.
const drag = async client => {
  const { x, y, width, height } = await plot(client).boundingBox()
  await client.mouse.move(x + 0.4 * width, y + 0.4 * height)
  await client.mouse.down()
  await client.mouse.move(x + 0.7 * width, y + 0.6 * height, { steps: 5 })
  await client.mouse.up()
}

await rt.write('views/tree/output/selection', ['files/north/run 1.run'])
await sizes(page)
const none = JSON.stringify(await limits())

await run(app, {
  'the first click gives the plot the size of the window': async () => {
    await second.addInitScript(url => (window.databrowser = url), await page.evaluate(() => window.databrowser))
    await second.goto(page.url())
    await hasSizeOf(second)

    await drag(page)
    await hasSizeOf(page)
    assert.equal(JSON.stringify(await limits()), none, 'the first drag zoomed the plot')
    await new Promise(resolve => setTimeout(resolve, 200))
    await drag(page)
    await until(limits, now => JSON.stringify(now) !== none, 'the second drag did not zoom the plot')
  },

  'a window that changes its size keeps the plot': async () => {
    const zoom = JSON.stringify(await limits())
    await resize(page, { width: 1000, height: 700 })
    await hasSizeOf(page)
    assert.equal(JSON.stringify(await limits()), zoom, 'the new size changed the zoom')
    // The user works in the other window, so this one leaves the plot as it is.
    await resize(second, { width: 800, height: 500 })
    await hasSizeOf(page)
  },
})
await second.close()
