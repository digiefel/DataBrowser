// Checks the mods of a project against the Julia host: starts `host.jl` on a folder with a folder
// `mods`, and shows the web client in headless Chromium. A JavaScript mod replaces the table, draws again
// when its file is saved, and an HTML mod in its place reads and writes the workspace through its
// bridge. Once the mod goes away, the table that comes with DataBrowserLive returns. Run with `npm test`.

import { chromium } from 'playwright'
import { createServer } from 'vite'
import { spawn } from 'node:child_process'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { fileURLToPath } from 'node:url'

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
const vite = await createServer({ root: fileURLToPath(new URL('..', import.meta.url)), logLevel: 'error', server: { port: 0, strictPort: false } })
const browser = await chromium.launch({ headless: true })
try {
  const output = createInterface(julia.stdout)
  const url = await new Promise(resolve => output.on('line', line => {
    const found = line.match(/Runtime interface at (.*)/)
    if (found) resolve(found[1])
  }))
  await vite.listen()
  const page = await browser.newPage({ viewport: { width: 1000, height: 600 } })
  const errors = []
  page.on('pageerror', error => errors.push(String(error)))
  await page.addInitScript(url => (window.databrowser = url), url)
  await page.goto(vite.resolvedUrls.local[0])
  const table = page.locator('[data-id="w-table"]')

  // The mod draws the window of the table.
  await table.locator('p.mod', { hasText: 'table first' }).waitFor({ timeout: 60000 })

  // A save of the mod draws the window again with the new code.
  writeFileSync(join(mods, 'table.js'), moduleMod('second'))
  await table.locator('p.mod', { hasText: 'table second' }).waitFor({ timeout: 20000 })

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

  // Without a mod, the table of DataBrowserLive draws the window again.
  rmSync(join(mods, 'table.html'))
  await table.locator('.rows .row').first().waitFor({ timeout: 20000 })

  if (errors.length) throw new Error(errors.join('\n'))
  console.log('ok')
} finally {
  await browser.close()
  await vite.close()
  // SIGTERM lets Julia remove its socket and its temporary folders. Julia can hang while it prints
  // the stacks of its threads at SIGTERM, if one of them is compiling, so SIGKILL ends it after 10 s.
  if (julia.kill()) {
    const kill = setTimeout(() => julia.kill('SIGKILL'), 10000)
    await new Promise(resolve => julia.on('exit', resolve))
    clearTimeout(kill)
  }
  rmSync(folder, { recursive: true, force: true })
}
process.exit()
