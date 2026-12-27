// Checks the mods of a project against the Julia host: starts `host.jl` on a folder with a folder
// `mods`, and shows the web client in headless Chromium. A JavaScript mod replaces the table, draws again
// when its file is saved, and an HTML mod in its place reads and writes the workspace through its
// bridge. A mod that is a folder loads the other files of the folder, and draws again when one of
// them is saved. A mod that gives the states of its views describes its view type to the host. A mod draws a widget for a value in the code. Once
// the mod goes away, the table that comes with DataBrowserLive returns. Run with `npm test`.

import { openBrowser } from './app.mjs'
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
const browser = await openBrowser()
try {
  const output = createInterface(julia.stdout)
  const url = await new Promise(resolve => output.on('line', line => {
    const found = line.match(/Runtime interface at (.*)/)
    if (found) resolve(found[1])
  }))
  // The answer of the host to an agent that asks for a picture of the view `id`. `hidden` is the page that draws it.
  const seen = async id => (await fetch(`${url.replace('ws:', 'http:')}/view/${id}`)).text()
  const expect = (said, text) => {
    if (!said.includes(text)) throw new Error(`the agent reads no "${text}": ${said}`)
  }
  await vite.listen()
  const hidden = await browser.newPage({ viewport: { width: 1600, height: 1200 } })
  await hidden.addInitScript(url => window === top && Object.assign(window, { databrowser: url, databrowserPictures: true }), url)
  await hidden.goto(vite.resolvedUrls.local[0])
  const page = await browser.newPage({ viewport: { width: 1000, height: 600 } })
  const errors = []
  // The check of the errors that an agent reads throws this one.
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

  // A picture of a plot waits until the figure is drawn, at the size that the agent asked for.
  expect(await seen('plot'), 'No errors')
  if (!(await hidden.locator('canvas').count())) throw new Error('the picture lacks the plot')

  // An agent gets a picture that shows the mod as it was saved just before, and the errors: of a mod that does not load, and
  // of one that fails when it draws.
  expect(await seen('table'), 'No errors')
  if ((await hidden.locator('p.mod').textContent()) !== 'table second') throw new Error('the picture lacks the saved mod')
  writeFileSync(join(mods, 'table.js'), 'export default {')
  expect(await seen('table'), 'mods/table.js failed to load: SyntaxError')
  writeFileSync(join(mods, 'table.js'), `export default { view: 'MetadataTable', render(el) { el.textContent = missing.name } }`)
  const failure = await seen('table')
  expect(failure, 'ReferenceError')
  expect(failure, 'mods/table.js:1:')
  expect(await seen('missing'), 'No view `missing`')

  // An HTML mod in its place runs in a frame. Through `databrowser` it reads the views of the
  // workspace, follows the label and a state of its own view, and writes them.
  rmSync(join(mods, 'table.js'))
  writeFileSync(join(mods, 'table.html'), `<!doctype html>
<meta name="databrowser-view" content="MetadataTable">
<p id="views"></p><p id="label"></p><p id="sort"></p>
<script>
  const { view, read, write, subscribe } = databrowser
  read('views').then(reply => (document.getElementById('views').textContent = 'views ' + reply.table.map(row => row.id).sort().join(',')))
  subscribe('view/' + view.id + '/label', async () => {
    document.getElementById('label').textContent = 'label ' + (await read('view/' + view.id + '/label')).text
  })
  write('view/' + view.id + '/label', 'Written by the frame')
  view.follow(['sort'], () => {
    document.getElementById('sort').textContent = 'sort ' + view.state.sort
    if (view.state.sort === '') view.write({ sort: 'label' })
  })
</script>`)
  const frame = table.frameLocator('iframe.mod')
  await frame.locator('#views', { hasText: 'views plot,table,tree' }).waitFor({ timeout: 20000 })
  await frame.locator('#label', { hasText: 'label Written by the frame' }).waitFor({ timeout: 20000 })
  await page.waitForFunction(() => document.querySelector('[data-id="w-table"] header .view')?.textContent === 'Written by the frame')
  // A state reaches the page from its own write, and from a script.
  await frame.locator('#sort', { hasText: 'sort label' }).waitFor({ timeout: 20000 })
  julia.stdin.write('DataBrowser.DataBrowserCore.write!(workspace, "view/table/state/sort", "id")\n')
  await frame.locator('#sort', { hasText: 'sort id' }).waitFor({ timeout: 20000 })

  // The picture waits for the answers that the page in the frame gets, and an agent also reads its errors.
  writeFileSync(join(mods, 'table.html'), readFileSync(join(mods, 'table.html'), 'utf8') + '<script>databrowser.read("views").then(() => { throw new Error("thrown in the frame") })</script>')
  expect(await seen('table'), 'thrown in the frame')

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

  // A widget for a value in the code: Julia names it, and a mod draws it. Without the mod, the two numbers have a widget each.
  const file = join(folder, 'pulse.jl')
  writeFileSync(file, 'pulse = Pulse(2, #= volt =# 0.8)\n')
  julia.stdin.write(`struct Pulse; width; height; end
DataBrowser.DataBrowserAPI.widget(::Type{Pulse}, width::Real, height::Real) = :pulse => (; unit="ms")
visualize!(workspace, DataBrowser.CodeView(; code="file/pulse.jl"); id="code")\n`)
  const code = page.locator('[data-id="w-code"]')
  await code.locator('.constant', { hasText: /^0.8$/ }).waitFor({ timeout: 60000 })
  const pulseMod = by => `export default {
  widget: 'pulse',
  render(el, constant) {
    const [width] = constant.parts
    const [button, slider] = ['button', 'div'].map(name => el.appendChild(document.createElement(name)))
    const show = () => (button.textContent = width.text + ' ' + constant.value.unit)
    constant.follow(show)
    show()
    button.className = 'wider'
    button.onclick = () => width.save(String(Number(width.text) + ${by}))
    width.render(slider)
  },
}`
  writeFileSync(join(mods, 'pulse.js'), pulseMod(1))
  await code.locator('.constant', { hasText: 'Pulse(' }).click()
  await code.locator('.wider', { hasText: '2 ms' }).click()
  // A change of one part leaves the rest of the code as it is, and the widget of the part follows.
  const saved = async text => {
    for (let tries = 0; readFileSync(file, 'utf8') !== text; tries++) {
      if (tries === 100) throw new Error(`the file holds ${readFileSync(file, 'utf8')}, and not ${text}`)
      await page.waitForTimeout(100)
    }
  }
  await saved('pulse = Pulse(3, #= volt =# 0.8)\n')
  await page.waitForFunction(() => document.querySelector('[data-id="w-code"] .field')?.value === '3')
  await code.locator('.field').press('ArrowUp')
  await code.locator('.wider', { hasText: '4 ms' }).waitFor()
  await saved('pulse = Pulse(4, #= volt =# 0.8)\n')
  // The open widget draws again when its mod is saved, and starts from the code in the file.
  writeFileSync(join(mods, 'pulse.js'), pulseMod(10).replace("' ' +", "' new ' +"))
  await code.locator('.wider', { hasText: '4 new ms' }).click({ timeout: 20000 })
  await saved('pulse = Pulse(14, #= volt =# 0.8)\n')
  rmSync(join(mods, 'pulse.js'))
  await code.locator('.constant', { hasText: /^14$/ }).waitFor({ timeout: 20000 })
  // The error of a method shows at the value in the code.
  julia.stdin.write('DataBrowser.DataBrowserAPI.widget(::Type{Pulse}, width::Real, height::Real) = error("too wide")\n')
  await code.locator('.constant.failed').click({ timeout: 20000 })
  await code.locator('.refused', { hasText: 'too wide' }).waitFor()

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
