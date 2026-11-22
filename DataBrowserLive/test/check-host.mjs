// Checks the client against the Julia host: starts `examples/live.jl`, shows its table view and
// its plot view in headless Chromium, and changes the selection and the code of the plot in Julia. Run with `npm test`.
//
// The page is `test/index.html`, where `rust-side.ts` takes the place of the Rust side of the
// client. This file does the work of the Rust side: it connects to the socket of the host and
// answers the four commands that the runtime client calls.

import { chromium } from 'playwright'
import { createServer } from 'vite'
import { decode, encode } from '@msgpack/msgpack'
import { spawn } from 'node:child_process'
import { mkdtempSync, readFileSync } from 'node:fs'
import net from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { strict as assert } from 'node:assert'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../..', import.meta.url))
// The folder of the workspace, where the host writes the path of its socket.
const folder = mkdtempSync(join(tmpdir(), 'databrowser-'))
const julia = spawn('julia', ['--project=examples', '--threads=auto', '-i', 'examples/live.jl', folder], {
  cwd: root,
  stdio: ['pipe', 'pipe', 'inherit'],
})
const vite = await createServer({ root: fileURLToPath(new URL('..', import.meta.url)), logLevel: 'error', server: { port: 0, strictPort: false } })
const browser = await chromium.launch({ headless: true })
try {
  // The host prints the folder once it serves.
  await new Promise(resolve => julia.stdout.on('data', text => String(text).includes('Runtime interface') && resolve()))
  await vite.listen()
  const page = await browser.newPage({ viewport: { width: 1000, height: 600 }, colorScheme: 'light' })
  const errors = []
  page.on('pageerror', error => errors.push(String(error)))

  // Each frame of the socket is a 4-byte little-endian length followed by one MessagePack map.
  const socket = net.createConnection(readFileSync(join(folder, 'databrowser.socket'), 'utf8'))
  const send = message => {
    const map = encode(message)
    const length = Buffer.alloc(4)
    length.writeUInt32LE(map.length)
    socket.write(Buffer.concat([length, map]))
  }
  // The address of each subscription, by its number, and the scans without a reply, by their request number.
  const subscriptions = new Map()
  const scans = new Map()
  let requests = 0
  let received = Buffer.alloc(0)
  socket.on('data', bytes => {
    received = Buffer.concat([received, bytes])
    while (received.length >= 4 && received.length >= 4 + received.readUInt32LE(0)) {
      const map = received.subarray(4, 4 + received.readUInt32LE(0))
      received = received.subarray(4 + map.length)
      const message = decode(map)
      if (message.op === 'revision') {
        for (const [id, address] of subscriptions) {
          if (address === message.address) page.evaluate(([id, revision]) => window.revision(id, revision), [id, message.revision]).catch(() => {})
        }
      } else if (message.op === 'error') scans.get(message.request)?.reject(new Error(message.message))
      // The page gets the reply to a scan as the host sent it.
      else scans.get(message.request)?.resolve(map.toString('base64'))
    }
  })
  await page.exposeFunction('rustSide', (command, { id, address, part, value }) => {
    // The host sends the revision again at each `subscribe`, so a later subscriber of an address gets it too.
    if (command === 'subscribe') {
      subscriptions.set(id, address)
      send({ op: 'subscribe', address })
    }
    if (command === 'unsubscribe') {
      const address = subscriptions.get(id)
      subscriptions.delete(id)
      if (![...subscriptions.values()].includes(address)) send({ op: 'unsubscribe', address })
    }
    if (command === 'write') send({ op: 'write', address, value })
    if (command !== 'scan') return null
    const request = ++requests
    send({ op: 'scan', request, address, ...part })
    return new Promise((resolve, reject) => scans.set(request, { resolve, reject }))
  })
  await page.goto(`${vite.resolvedUrls.local[0]}test/index.html`)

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
      // The second series is the most frequent colour far from the first: a line also has pixels a step or two from its colour.
      const far = (a, b) => [0, 8, 16].some(shift => Math.abs(((a >> shift) & 255) - ((b >> shift) & 255)) > 40)
      const coloured = byCount.filter(pixel => !grey(pixel))
      const series = [coloured[0], coloured.find(pixel => far(pixel, coloured[0]))].filter(pixel => pixel !== undefined)
      return { size: counts.size, background: hex(byCount[0]), series: series.map(hex).sort() }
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

  // New code of the plot, defined in Julia, reaches the plot without a request from the client.
  const lines = await picture()
  julia.stdin.write(`register_plot!(project, :iv; label="I–V", setup=selection -> Figure(), draw=(selection, figure) -> scatter!(Axis(figure[1, 1]), only(selection).data.Current_A, only(selection).data.VoltageHigh_V))\n`)
  const points = await changed(lines)

  // The window names the plot that it draws. A second plot registered for the items joins the
  // picker of plots, and the plot picked there is the one drawn.
  const named = label => page.waitForFunction(label => document.querySelector('.plot > button')?.textContent === label, label)
  await named('I–V')
  julia.stdin.write(`register_plot!(project, :iv; label="Swapped", setup=selection -> Figure(), draw=(selection, figure) -> lines!(Axis(figure[1, 1]), only(selection).data.VoltageHigh_V, only(selection).data.Current_A))\n`)
  for (let tries = 0; ; tries++) {
    assert(tries < 100, 'the picker does not list the second plot')
    await page.locator('.plot > button').click()
    if ((await page.locator('db-picker li').count()) === 2) break
    await page.keyboard.press('Escape')
    await page.waitForTimeout(100)
  }
  await page.keyboard.type('swa')
  await page.keyboard.press('Enter')
  await named('Swapped')
  await changed(points)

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
