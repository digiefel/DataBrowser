// Checks the mods of a project against the Julia host: starts `host.jl` on a folder with a folder
// `mods`, and shows the web client in headless Chromium. A JavaScript mod replaces the table, draws again
// when its file is saved, and an HTML mod in its place reads and writes the workspace through its
// bridge. A mod that is a folder loads the other files of the folder, and draws again when one of
// them is saved. A mod that gives the states of its views describes its view type to the host. Once
// the mod goes away, the table that comes with DataBrowserLive returns. Run with `npm test`.

import { chromium } from 'playwright'
import { createServer } from 'vite'
import { spawn } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { fileURLToPath } from 'node:url'
import { stop } from './app.mjs'

const root = fileURLToPath(new URL('../../../..', import.meta.url))
// The folder of the project, with its mods.
const folder = mkdtempSync(join(tmpdir(), 'databrowser-'))
const mods = join(folder, 'mods')
mkdirSync(mods)
// A JavaScript mod of the table: the id of its view, and the text `text`.
const moduleMod = text => `export default {
  view: 'MetadataTable',
  render(el, rt, view) { el.innerHTML = '<p class="mod">' + view.id + ' ${text}</p>' },
}`
writeFileSync(join(mods, 'table.js'), moduleMod('first'))

const julia = spawn('julia', ['--project=examples', '--threads=auto', '-i', 'lib/DataBrowserLive/web/test/host.jl', folder], {
  cwd: root,
  stdio: ['pipe', 'pipe', 'inherit'],
})
// Vite serves the folder `mods` at `/mods/`, as the window of the desktop app does.
const serveMods = {
  name: 'serve-mods',
  configureServer(server) {
    server.middlewares.use('/mods/', (request, response, next) => {
      const file = join(mods, decodeURIComponent(request.url.split('?')[0]))
      if (!file.startsWith(mods) || !statSync(file, { throwIfNoEntry: false })?.isFile()) return next()
      response.setHeader('Access-Control-Allow-Origin', '*')
      response.setHeader('Content-Type', file.endsWith('.js') ? 'text/javascript' : 'text/html')
      response.end(readFileSync(file))
    })
  },
}
const vite = await createServer({ root: fileURLToPath(new URL('..', import.meta.url)), logLevel: 'error', server: { port: 0, strictPort: false }, plugins: [serveMods] })
const browser = await chromium.launch({ headless: true })
try {
  const output = createInterface(julia.stdout)
  const printed = start => new Promise(resolve => output.on('line', line => line.startsWith(start) && resolve(line.slice(start.length))))
  const [url, agents] = await Promise.all([printed('Runtime interface at '), printed('Agents at ')])
  // What an agent reads about the view `id`, once it holds `text`.
  const seen = async (id, text) => {
    let said = ''
    for (let tries = 0; tries < 50; tries++) {
      said = await (await fetch(`${agents}/view/${id}`)).text()
      if (said.includes(text)) return said
      await new Promise(resolve => setTimeout(resolve, 200))
    }
    throw new Error(`the agent reads no "${text}" about the view ${id}: ${said}`)
  }
  await vite.listen()
  const page = await browser.newPage({ viewport: { width: 1000, height: 600 } })
  const errors = []
  // The checks of the errors that an agent reads throw this one.
  page.on('pageerror', error => String(error).includes('thrown in the frame') || errors.push(String(error)))
  // Playwright also runs this script in the frame of an HTML mod, sometimes after the bridge has set
  // `databrowser` there, so it sets the address only in the web client.
  await page.addInitScript(url => window === top && (window.databrowser = url), url)
  await page.goto(vite.resolvedUrls.local[0])
  const table = page.locator('[data-id="w-table"]')

  // The mod draws the window of the table.
  await table.locator('p.mod', { hasText: 'table first' }).waitFor({ timeout: 60000 })

  // A save of the mod draws the window again with the new code.
  writeFileSync(join(mods, 'table.js'), moduleMod('second'))
  await table.locator('p.mod', { hasText: 'table second' }).waitFor({ timeout: 20000 })

  // An agent reads the errors of the mod: of a mod that does not load, whose last version stays, and of one that
  // fails when it draws. They go when the mod works again.
  writeFileSync(join(mods, 'table.js'), 'export default {')
  await seen('table', 'mods/table.js: SyntaxError')
  writeFileSync(join(mods, 'table.js'), `export default { view: 'MetadataTable', render(el) { el.textContent = missing.name } }`)
  const failure = await seen('table', 'view/table: ReferenceError')
  if (!failure.includes('mods/table.js:1:') || failure.includes('SyntaxError')) throw new Error(`the agent reads ${failure}`)
  writeFileSync(join(mods, 'table.js'), moduleMod('repaired'))
  await table.locator('p.mod', { hasText: 'table repaired' }).waitFor({ timeout: 20000 })
  await seen('table', 'no errors')
  await seen('missing', 'No view `missing`')

  // An HTML mod in its place runs in a frame. Through `databrowser` it reads the views of the
  // workspace, follows the label of its own view, and writes it.
  rmSync(join(mods, 'table.js'))
  writeFileSync(join(mods, 'table.html'), `<!doctype html>
<meta name="databrowser-view" content="MetadataTable">
<p id="views"></p><p id="label"></p>
<script>
  const { view, read, write, subscribe } = databrowser
  read('views').then(reply => (document.getElementById('views').textContent = 'views ' + reply.table.map(row => row.id).sort().join(',')))
  subscribe('view/' + view.id + '/label', async () => {
    document.getElementById('label').textContent = 'label ' + (await read('view/' + view.id + '/label')).text
  })
  write('view/' + view.id + '/label', 'Written by the frame')
</script>`)
  const frame = table.frameLocator('iframe.mod')
  await frame.locator('#views', { hasText: 'views plot,table,tree' }).waitFor({ timeout: 20000 })
  await frame.locator('#label', { hasText: 'label Written by the frame' }).waitFor({ timeout: 20000 })
  await page.waitForFunction(() => document.querySelector('[data-id="w-table"] header .view')?.textContent === 'Written by the frame')

  // An agent also reads the errors of the page in the frame.
  await page.frames().find(inner => inner.parentFrame()).evaluate(() => void setTimeout(() => { throw new Error('thrown in the frame') }))
  await seen('table', 'thrown in the frame')

  // A window of the desktop app gives no picture of a view that the command palette covers.
  await page.evaluate(() => (window.nativeWebViews = { window: 1 }))
  await page.keyboard.press('Alt+P')
  await page.locator('db-picker').waitFor()
  await seen('table', 'something lies over the view')
  await page.keyboard.press('Escape')
  await page.locator('db-picker').waitFor({ state: 'detached' })
  await page.evaluate(() => delete window.nativeWebViews)

  // The frame fills the window below its title bar.
  const { page: inner, body } = await table.locator('iframe.mod').evaluate(frame => ({
    page: [frame.clientWidth, frame.clientHeight],
    body: [frame.parentElement.clientWidth, frame.parentElement.clientHeight],
  }))
  if (String(inner) !== String(body)) throw new Error(`the page of the HTML mod is ${inner} pixels in a window of ${body}`)

  // A mod that is a folder: its page loads `draw.js` next to it, and a save of `draw.js` draws the
  // window again.
  rmSync(join(mods, 'table.html'))
  mkdirSync(join(mods, 'table'))
  const drawing = text => `document.getElementById('drawn').textContent = databrowser.view.id + ' ${text}'`
  writeFileSync(join(mods, 'table', 'draw.js'), drawing('from a folder'))
  writeFileSync(join(mods, 'table', 'index.html'), `<!doctype html>
<meta name="databrowser-view" content="MetadataTable">
<p id="drawn"></p>
<script src="draw.js"></script>`)
  await frame.locator('#drawn', { hasText: 'table from a folder' }).waitFor({ timeout: 20000 })
  writeFileSync(join(mods, 'table', 'draw.js'), drawing('saved again'))
  await frame.locator('#drawn', { hasText: 'table saved again' }).waitFor({ timeout: 20000 })

  // A mod that gives the states of its views describes a new view type to the host, which lists it.
  writeFileSync(join(mods, 'sketch.js'), `export default { view: 'Sketch', state: { text: 'hi' }, render(el) {} }`)
  const types = () =>
    new Promise(resolve => {
      const read = line => line.startsWith('types ') && (output.off('line', read), resolve(line.slice(6).split(',')))
      output.on('line', read)
      julia.stdin.write('println("types ", join(read(workspace, "viewtypes").table.type, ","))\n')
    })
  let listed = []
  for (let tries = 0; tries < 100 && !listed.includes('Sketch'); tries++) listed = await types(), await page.waitForTimeout(100)
  if (!listed.includes('Sketch')) throw new Error('the host does not list the view type that the mod describes')
  rmSync(join(mods, 'sketch.js'))

  // Without a mod, the table of DataBrowserLive draws the window again.
  rmSync(join(mods, 'table'), { recursive: true })
  await table.locator('.rows .row').first().waitFor({ timeout: 20000 })

  if (errors.length) throw new Error(errors.join('\n'))
  console.log('ok')
} finally {
  await browser.close()
  await vite.close()
  await stop(julia)
  rmSync(folder, { recursive: true, force: true })
}
process.exit()
