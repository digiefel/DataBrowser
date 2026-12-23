// Checks the client against the Julia host: starts `host.jl`, shows its table view and
// its plot view in headless Chromium, zooms the plot along x, changes the selection and the code of the plot in Julia, and
// wires the plot to the selection of the table. Run with `npm test`.

import { chromium } from 'playwright'
import { decode, encode } from '@msgpack/msgpack'
import { createServer } from 'vite'
import { spawn } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { strict as assert } from 'node:assert'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../../../..', import.meta.url))
// The folder of the project.
const folder = mkdtempSync(join(tmpdir(), 'databrowser-'))
const julia = spawn('julia', ['--project=examples', '--threads=auto', '-i', 'lib/DataBrowserLive/web/test/host.jl', folder], {
  cwd: root,
  stdio: ['pipe', 'pipe', 'inherit'],
})
const vite = await createServer({ root: fileURLToPath(new URL('..', import.meta.url)), logLevel: 'error', server: { port: 0, strictPort: false } })
// A plot draws with WebGPU. On Linux, SwiftShader, Chromium's own implementation of a GPU on the
// processor, draws it, so that the check also runs on a machine without a GPU. Elsewhere the GPU draws,
// in the full Chromium without a window, because its headless shell has no WebGPU there.
const browser = await chromium.launch(process.platform === 'linux'
  ? { headless: true, args: ['--enable-unsafe-webgpu', '--enable-features=Vulkan', '--use-vulkan=swiftshader', '--use-angle=swiftshader', '--ignore-gpu-blocklist', '--enable-unsafe-swiftshader'] }
  : { channel: 'chromium', headless: true, args: ['--enable-unsafe-webgpu'] })
try {
  // The host prints the address of its WebSocket once it serves.
  const output = createInterface(julia.stdout)
  const url = await new Promise(resolve => output.on('line', line => {
    const found = line.match(/Runtime interface at (.*)/)
    if (found) resolve(found[1])
  }))
  await vite.listen()
  const page = await browser.newPage({ viewport: { width: 1000, height: 600 }, colorScheme: 'light' })
  const errors = []
  page.on('pageerror', error => errors.push(String(error)))

  // The page connects to the host at the address that this variable holds.
  await page.addInitScript(url => (window.databrowser = url), url)
  await page.goto(vite.resolvedUrls.local[0])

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
  const canvas = window => page.locator('.plot').nth(window).locator('canvas')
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

  // The table shows the two selected items, and the plot draws them.
  const rows = page.locator('[data-id="w-table"] .rows .row')
  await rows.nth(1).waitFor()
  await picture()

  // The zoom of the plot, as the state `limits` of its view keeps it: [xmin, ymin, xmax, ymax], or
  // [] before the first zoom.
  const limits = () =>
    new Promise(resolve => {
      const read = line => line.startsWith('limits ') && (output.off('line', read), resolve(JSON.parse(line.slice(7))))
      output.on('line', read)
      julia.stdin.write('println("limits [", join(try read(workspace, "view/plot/state/limits/1,1").values catch; Float64[] end, ","), "]")\n')
    })
  // Each scroll over the plot while x is held zooms along x only, and the view keeps the zoom.
  const box = await canvas(0).boundingBox()
  const centre = [box.x + box.width / 2, box.y + box.height / 2]
  await page.mouse.move(...centre)
  const zoom = async before => {
    await page.keyboard.down('x')
    // The check makes the event itself: when Chromium draws without a graphics card, it drops some
    // scrolls of `page.mouse.wheel`, and the page never gets them.
    await canvas(0).evaluate((canvas, [clientX, clientY]) => canvas.dispatchEvent(new WheelEvent('wheel', { clientX, clientY, deltaY: -200, bubbles: true, cancelable: true })), centre)
    await page.keyboard.up('x')
    for (let tries = 0; tries < 50; tries++) {
      const after = await limits()
      if (JSON.stringify(after) !== JSON.stringify(before)) return after
      await page.waitForTimeout(100)
    }
    throw new Error('the view kept no zoom')
  }
  const once = await zoom([])
  const twice = await zoom(once)
  assert(twice[2] - twice[0] < once[2] - once[0], 'the scroll did not zoom along x')
  assert.deepEqual([twice[1], twice[3]], [once[1], once[3]], 'the scroll zoomed along y')
  const first = await picture()

  // A change of the selection in Julia reaches the table and the plot without a request from the client.
  julia.stdin.write('select!(tree, files[1:1])\n')
  await page.waitForFunction(() => document.querySelectorAll('[data-id="w-table"] .rows .row').length === 1)
  await changed(first)

  // New code of the plot, defined in Julia, reaches the plot without a request from the client.
  const lines = await picture()
  julia.stdin.write(`register_plot!(project, :iv; label="I–V", setup=(data, metadata) -> Figure(), draw=(data, metadata, figure) -> scatter!(Axis(figure[1, 1]), only(data).Current_A, only(data).VoltageHigh_V))\n`)
  const points = await changed(lines)

  // The window names the plot that it draws. A second plot registered for the items joins the
  // picker of plots, and the plot picked there is the one drawn.
  const named = label => page.waitForFunction(label => document.querySelector('.plot > button')?.textContent === label, label)
  await named('I–V')
  julia.stdin.write(`register_plot!(project, :iv; label="Swapped", setup=(data, metadata) -> Figure(), draw=(data, metadata, figure) -> lines!(Axis(figure[1, 1]), only(data).VoltageHigh_V, only(data).Current_A))\n`)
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

  // Alt+V splits the window of the plot, and the new window shows a copy of the plot view.
  await canvas(0).click()
  const windows = await page.locator('db-window').count()
  await page.keyboard.press('Alt+V')
  await page.locator('db-window').nth(windows).waitFor()
  await picture(1)
  await picture(0)

  // A click on a line of the tree selects its item alone, and Shift and the Down key add the next
  // line, so the table shows one item and then two. A click on a row of the table selects it.
  const shown = count => page.waitForFunction(count => document.querySelectorAll('[data-id="w-table"] .rows .row').length === count, count)
  const line = page.locator('[data-id="w-tree"] .tree-line:not(.group)').first()
  const name = (await line.textContent()).trim()
  const alone = rows.filter({ hasText: name })
  await line.click()
  await alone.waitFor()
  await shown(1)
  // A letter that no label starts with selects nothing, also when the host takes a second to answer.
  const busy = new Promise(resolve => output.on('line', line => line === 'busy' && resolve()))
  julia.stdin.write('lock(() -> (println("busy"); sleep(1)), workspace.views.lock)\n')
  await busy
  await page.keyboard.press('x')
  await page.waitForTimeout(1500)
  assert.equal(await alone.count(), 1, 'a letter that no label starts with selected another item')
  await page.keyboard.press('Shift+ArrowDown')
  await shown(2)
  await rows.nth(1).click()
  await page.waitForFunction(() => document.querySelector('[data-id="w-table"] .rows .row.selected')?.dataset.row === '1')
  await page.keyboard.press('ArrowUp')
  await page.waitForFunction(() => document.querySelector('[data-id="w-table"] .rows .row.selected')?.dataset.row === '0')

  // The words typed in the field of the tree go to the state search, and the host shows the items
  // whose label contains one of them.
  const files = page.locator('[data-id="w-tree"] .tree-line:not(.group)')
  const all = await files.count()
  await page.locator('[data-id="w-tree"] .tree-filter').fill('junction_31')
  await page.waitForFunction(() => document.querySelectorAll('[data-id="w-tree"] .tree-line:not(.group)').length === 1)
  assert.match(await files.first().textContent(), /Junction_31/)
  await page.locator('[data-id="w-tree"] .tree-filter').fill('')
  await page.waitForFunction(all => document.querySelectorAll('[data-id="w-tree"] .tree-line:not(.group)').length === all, all)

  // Alt+Q closes the window of the tree while the table and the plot follow its selection. Undo
  // brings the tree back, with the same items selected.
  const selected = page.locator('[data-id="w-tree"] .tree-line.selected')
  const kept = await selected.count()
  await page.locator('[data-id="w-tree"] header').click()
  await page.keyboard.press('Alt+Q')
  await page.locator('[data-id="w-tree"]').waitFor({ state: 'detached' })
  await page.keyboard.press('ControlOrMeta+z')
  await page.waitForFunction(kept => document.querySelectorAll('[data-id="w-tree"] .tree-line.selected').length === kept, kept)

  // The button beside the label of the plot says where the plot takes its items from. Dragged onto
  // the table, it makes the plot follow the selection of the table. A click on it lists the choices,
  // among them one that keeps the items shown now.
  const source = label => page.waitForFunction(label => document.querySelector('[data-id="w-plot"] header .wire span')?.textContent === label, label)
  const plug = page.locator('[data-id="w-plot"] header .wire')
  const from = await plug.boundingBox()
  const to = await page.locator('[data-id="w-table"]').boundingBox()
  await page.mouse.move(from.x + from.width / 2, from.y + from.height / 2)
  await page.mouse.down()
  await page.mouse.move(to.x + to.width / 2, to.y + to.height / 2, { steps: 5 })
  await page.mouse.up()
  await source(await page.locator('[data-id="w-table"] header .view').textContent())
  await plug.click()
  await page.keyboard.type('keep')
  await page.keyboard.press('Enter')
  await source('fixed')

  // The host answers a write that carries a number: with an empty map once it has the value, and
  // with its error when it refuses the value, such as a cache limit that is no size.
  const socket = new WebSocket(url)
  socket.binaryType = 'arraybuffer'
  await new Promise(resolve => (socket.onopen = resolve))
  const answer = message =>
    new Promise(resolve => {
      socket.onmessage = ({ data }) => resolve(decode(new Uint8Array(data, 5)))
      socket.send(encode(message))
    })
  assert.match((await answer({ op: 'write', id: 1, address: 'config', value: { cache_memory_limit: 'a lot' } })).message, /takes a size/)
  assert.deepEqual(await answer({ op: 'write', id: 2, address: 'config', value: { cache_memory_limit: '1 GB' } }), {})
  socket.close()

  // The setting `keys` gives a chord to a command of the project, which runs in Julia on the view of
  // the focused window. The tree selects its first file, and the table shows it.
  const notice = text => page.waitForFunction(text => document.querySelector('footer .notice')?.textContent.includes(text), text)
  julia.stdin.write('register_command!(project, "first-file"; title="Select the first file", run=(workspace, view) -> select!(view, files[1:1]))\n')
  julia.stdin.write('register_command!(project, "broken"; title="Broken", run=(workspace, view) -> error("no signal"))\n')
  julia.stdin.write('runs = Ref(0); register_command!(project, "count"; title="Count", run=(workspace, view) -> error("run $(runs[] += 1)"))\n')
  julia.stdin.write('DataBrowser.DataBrowserCore.write!(workspace, "client/DataBrowserLive/keys", Dict("ctrl+k g" => "first-file", "Ctrl+K Shift+B" => "broken", "Alt+M" => "count", "Alt+Z" => ""))\n')
  julia.stdin.write('select!(tree, files[1:2]); println("keys set")\n')
  await new Promise(resolve => output.on('line', line => line.endsWith('keys set') && resolve()))
  // The button that zooms a window names its key, which the setting takes away.
  await page.waitForFunction(() => document.querySelector('[data-command="window.zoom"]')?.title === 'Zoom window')
  await page.locator('[data-id="w-tree"] header .kind').click()
  const countSelected = count => page.waitForFunction(count => document.querySelectorAll('[data-id="w-tree"] .tree-line.selected').length === count, count)
  await countSelected(2)
  // While the user holds a key, the browser repeats its event, as each `down` after the first does here.
  const hold = async (modifier, key) => {
    await page.keyboard.down(modifier)
    for (let n = 0; n < 4; n++) await page.keyboard.down(key)
    await page.keyboard.up(key)
    await page.keyboard.up(modifier)
  }
  await hold('Control', 'k')
  await notice('Ctrl+K')
  await page.keyboard.press('g')
  await countSelected(1)
  // A command that fails says why, and a chord that runs nothing says so.
  await page.keyboard.press('Control+K')
  await page.keyboard.press('Shift+B')
  await notice('no signal')
  await page.keyboard.press('Control+K')
  await page.keyboard.press('q')
  await notice('runs no command')
  // A held key runs a command of the project once.
  await hold('Alt', 'm')
  await notice('run 1')
  await page.keyboard.press('Alt+M')
  await notice('run 2')

  // The setting took Alt+Z from the zoom of a window. "Change keys" gives the zoom another key, which
  // the workspace keeps, and the command palette lists the commands of the project beside the others.
  const zoomed = page.locator('db-window [data-command="window.zoom"][aria-pressed="true"]')
  await page.keyboard.press('Alt+Z')
  assert.equal(await zoomed.count(), 0, 'Alt+Z still zooms')
  await page.keyboard.press('Alt+P')
  await page.locator('db-picker li', { hasText: 'Select the first file' }).waitFor()
  await page.keyboard.type('change keys')
  await page.keyboard.press('Enter')
  await page.keyboard.type('window.zoom')
  await page.keyboard.press('Enter')
  await page.keyboard.press('Alt+G')
  await page.keyboard.press('Enter')
  await page.waitForFunction(() => document.querySelector('[data-command="window.zoom"]')?.title.endsWith('Alt+G'))
  await page.keyboard.press('Alt+G')
  await zoomed.first().waitFor({ state: 'attached' })
  await page.keyboard.press('Alt+G')

  if (errors.length) throw new Error(errors.join('\n'))
  console.log('ok')
} finally {
  await browser.close()
  await vite.close()
  // SIGTERM lets Julia remove its socket and its temporary folders.
  if (julia.kill()) await new Promise(resolve => julia.on('exit', resolve))
  rmSync(folder, { recursive: true, force: true })
}
// The runtime client of the check would otherwise connect again without end.
process.exit()
