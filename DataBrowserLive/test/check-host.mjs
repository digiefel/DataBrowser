// Checks the client against the Julia host: starts `examples/live.jl`, shows its table view and
// its plot view in headless Chromium, and changes the selection in Julia. Run with
// `npm run test:host`.

import { chromium } from 'playwright'
import { createServer } from 'vite'
import { spawn } from 'node:child_process'
import net from 'node:net'
import { strict as assert } from 'node:assert'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../..', import.meta.url))
// A free port, so that the check never reaches another host that runs on this machine.
const port = await new Promise(resolve => {
  const probe = net.createServer().listen(0, () => {
    const { port } = probe.address()
    probe.close(() => resolve(port))
  })
})
const julia = spawn('julia', ['--project=examples', '--threads=auto', '-i', 'examples/live.jl'], {
  cwd: root,
  stdio: ['pipe', 'pipe', 'inherit'],
  env: { ...process.env, DATABROWSER_PORT: String(port) },
})
const vite = await createServer({ root: fileURLToPath(new URL('..', import.meta.url)), logLevel: 'error', server: { port: 0, strictPort: false } })
const browser = await chromium.launch({ headless: true })
try {
  // The host prints its address once it serves.
  await new Promise(resolve => julia.stdout.on('data', text => String(text).includes('Runtime interface') && resolve()))
  await vite.listen()
  const page = await browser.newPage({ viewport: { width: 1000, height: 600 }, colorScheme: 'light' })
  const errors = []
  page.on('pageerror', error => errors.push(String(error)))
  await page.goto(`${vite.resolvedUrls.local[0]}?host=ws://127.0.0.1:${port}/runtime`)

  // What a screenshot of a plot shows: the number of its colours, the colour of its background,
  // and the colours of its two series, which are the two most frequent colours that are not grey.
  const colours = png =>
    page.evaluate(async url => {
      const image = new Image()
      image.src = url
      await image.decode()
      const context = new OffscreenCanvas(image.width, image.height).getContext('2d')
      context.drawImage(image, 0, 0)
      const counts = new Map()
      for (const pixel of new Uint32Array(context.getImageData(0, 0, image.width, image.height).data.buffer)) counts.set(pixel, (counts.get(pixel) ?? 0) + 1)
      // A pixel holds its red, green and blue from the lowest byte up.
      const hex = pixel => [0, 8, 16].map(shift => ((pixel >> shift) & 255).toString(16).padStart(2, '0')).join('')
      const grey = pixel => Math.max(pixel & 255, (pixel >> 8) & 255, (pixel >> 16) & 255) - Math.min(pixel & 255, (pixel >> 8) & 255, (pixel >> 16) & 255) < 80
      const byCount = [...counts].sort((a, b) => b[1] - a[1]).map(([pixel]) => pixel)
      return { size: counts.size, background: hex(byCount[0]), series: byCount.filter(pixel => !grey(pixel)).slice(0, 2).map(hex).sort() }
    }, `data:image/png;base64,${png}`)
  // The picture of a plot: a screenshot of its canvas, taken once the canvas has more than one
  // colour and two screenshots in a row are the same.
  const canvas = window => page.frameLocator('.plot iframe').nth(window).locator('canvas')
  const picture = async (window = 0) => {
    for (let before = '', tries = 0; tries < 200; tries++) {
      // A screenshot fails while the page replaces the canvas.
      const png = await canvas(window).screenshot({ timeout: 1000 }).then(image => image.toString('base64'), () => '')
      if (png && png === before && (await colours(png)).size > 1) return png
      before = png
      await page.waitForTimeout(100)
    }
    throw new Error('the plot paints no steady picture')
  }
  // The picture of the plot once it is another one than `before`.
  const changed = async before => {
    for (let tries = 0; tries < 50; tries++) {
      const png = await picture()
      if (png !== before) return png
    }
    throw new Error('the plot did not change')
  }

  // The table shows the two selected items, and the plot draws them on the background of a light window.
  const rows = page.locator('.rows .row')
  await rows.nth(1).waitFor()
  const light = await picture()
  assert.equal((await colours(light)).background, 'ffffff')

  // Under a dark appearance, the plot has the background of a dark window and the same series colours.
  await page.emulateMedia({ colorScheme: 'dark' })
  const dark = await changed(light)
  assert.equal((await colours(dark)).background, '15161a')
  // WGLMakie blends a line a little with the background, so each channel may differ by a few steps of 255.
  const channels = series => series.flatMap(colour => colour.match(/../g).map(channel => parseInt(channel, 16)))
  const [inDark, inLight] = [channels((await colours(dark)).series), channels((await colours(light)).series)]
  assert(inDark.length === 6 && inDark.every((channel, i) => Math.abs(channel - inLight[i]) <= 8), `the series colours differ: ${inDark} and ${inLight}`)

  // A selection made in Julia reaches the table and the plot without a request from the client.
  julia.stdin.write('select!(workspace, selection(workspace).id[1:1])\n')
  await page.waitForFunction(() => document.querySelectorAll('.rows .row').length === 1)
  await changed(dark)

  // A key pressed in the page of the plot runs its command of the client: Alt+V splits the
  // window, and the new window shows the same plot view in a page of its own.
  await canvas(0).click()
  await page.keyboard.press('Alt+V')
  await page.locator('db-window').nth(3).waitFor()
  await picture(1)
  await picture(0)

  if (errors.length) throw new Error(errors.join('\n'))

  // Closing the host in Julia also ends the pages of the plots.
  const url = await page.locator('.plot iframe').first().getAttribute('src')
  julia.stdin.write('close(server)\n')
  for (let tries = 0; await fetch(url).then(() => true, () => false); tries++) {
    assert(tries < 50, 'the page of the plot is still served')
    await page.waitForTimeout(100)
  }
  console.log('ok')
} finally {
  await browser.close()
  await vite.close()
  julia.kill('SIGKILL')
}
