// Checks the client against the Julia host: starts `examples/live.jl`, shows its table view and
// its plot view in headless Chromium, and changes the selection in Julia. Run with
// `npm run test:host`.

import { chromium } from 'playwright'
import { createServer } from 'vite'
import { spawn } from 'node:child_process'
import { strict as assert } from 'node:assert'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../..', import.meta.url))
const julia = spawn('julia', ['--project=examples', '--threads=auto', '-i', 'examples/live.jl'], { cwd: root, stdio: ['pipe', 'pipe', 'inherit'] })
const vite = await createServer({ root: fileURLToPath(new URL('..', import.meta.url)), logLevel: 'error', server: { port: 0, strictPort: false } })
const browser = await chromium.launch({ headless: true })
try {
  // The host prints its address once it serves.
  await new Promise(resolve => julia.stdout.on('data', text => String(text).includes('Runtime interface') && resolve()))
  await vite.listen()
  const page = await browser.newPage({ viewport: { width: 1000, height: 600 } })
  const errors = []
  page.on('pageerror', error => errors.push(String(error)))
  await page.goto(vite.resolvedUrls.local[0])

  // The picture of the plot: a screenshot of its canvas, taken once the canvas has more than one
  // colour and two screenshots in a row are the same.
  const canvas = page.frameLocator('.plot iframe').locator('canvas')
  const colours = png =>
    page.evaluate(async url => {
      const image = new Image()
      image.src = url
      await image.decode()
      const context = new OffscreenCanvas(image.width, image.height).getContext('2d')
      context.drawImage(image, 0, 0)
      return new Set(new Uint32Array(context.getImageData(0, 0, image.width, image.height).data.buffer)).size
    }, `data:image/png;base64,${png}`)
  const picture = async () => {
    for (let before = '', tries = 0; tries < 200; tries++) {
      // A screenshot fails while the page replaces the canvas.
      const png = await canvas.screenshot({ timeout: 1000 }).then(image => image.toString('base64'), () => '')
      if (png && png === before && (await colours(png)) > 1) return png
      before = png
      await page.waitForTimeout(100)
    }
    throw new Error('the plot paints no steady picture')
  }

  // The table shows the two selected items, and the plot draws them.
  const rows = page.locator('.rows .row')
  await rows.nth(1).waitFor()
  const two = await picture()

  // A click on a header sorts the rows in the host, and a second click reverses them.
  const label = page.locator('.table .header > div', { hasText: /^label$/ })
  const first = () => page.locator('.rows .row[data-row="0"]').getAttribute('data-id')
  await label.click({ position: { x: 20, y: 12 } })
  await page.locator('.table .header > [aria-sort="ascending"]').waitFor()
  const ascending = await first()
  await label.click({ position: { x: 20, y: 12 } })
  await page.waitForFunction(id => document.querySelector('.rows .row[data-row="0"]')?.dataset.id !== id, ascending)

  // A selection made in Julia reaches the table and the plot without a request from the client.
  julia.stdin.write('select!(workspace, selection(workspace).id[1:1])\n')
  await page.waitForFunction(() => document.querySelectorAll('.rows .row').length === 1)
  for (let tries = 0; (await picture()) === two; tries++) assert(tries < 50, 'the plot did not change')

  if (errors.length) throw new Error(errors.join('\n'))
  console.log('ok')
} finally {
  await browser.close()
  await vite.close()
  julia.kill('SIGKILL')
}
