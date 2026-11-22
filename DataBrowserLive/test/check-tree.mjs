// Checks the tree renderer against the Julia host: serves a workspace of a folder with two
// subfolders, and expands, collapses and selects in the tree in headless Chromium. Run with
// `node test/check-tree.mjs`. With SCREENSHOTS set to a folder, it also saves a picture of the
// client there, dark and light.

import { chromium } from 'playwright'
import { createServer } from 'vite'
import { spawn } from 'node:child_process'
import { strict as assert } from 'node:assert'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

// The files of the workspace, and the files that the workspace writes, live in a temporary folder.
const folder = mkdtempSync(join(tmpdir(), 'check-tree-'))
for (const name of ['run1/a.txt', 'run1/b.txt', 'run1/c.txt', 'run2/d.txt', 'run2/e.txt', 'top.txt']) {
  mkdirSync(join(folder, 'data', name, '..'), { recursive: true })
  writeFileSync(join(folder, 'data', name), name)
}
const host = `
using DataBrowser
Base.set_active_project(joinpath(pwd(), "Project.toml"))
project = define_project("Tree")
register_item!(project, :note; detect=file -> endswith(file.filename, ".txt"),
    read=file -> read(file.filepath, String), label=(data, metadata) -> metadata[:filename])
workspace = open_workspace(project, joinpath(pwd(), "data"); cache=false)
wait_workspace_idle!(workspace)
visualize!(workspace, TreeView(); id="tree")
visualize!(workspace, TableView(); id="table")
server = serve(workspace; port=8713)
println("Runtime interface ready")
wait(server)
`
const root = fileURLToPath(new URL('../..', import.meta.url))
const julia = spawn('julia', [`--project=${root}`, '--threads=auto', '-e', host], { cwd: folder, stdio: ['ignore', 'pipe', 'inherit'] })
const vite = await createServer({ root: fileURLToPath(new URL('..', import.meta.url)), logLevel: 'error', server: { port: 0, strictPort: false } })
const browser = await chromium.launch({ headless: true })
try {
  await new Promise(resolve => julia.stdout.on('data', text => String(text).includes('Runtime interface') && resolve()))
  await vite.listen()
  const page = await browser.newPage({ viewport: { width: 1400, height: 800 }, deviceScaleFactor: 2 })
  const errors = []
  page.on('pageerror', error => errors.push(String(error)))
  await page.goto(`${vite.resolvedUrls.local[0]}?host=ws://127.0.0.1:8713/runtime`)

  const lines = page.locator('.tree-line')
  const labels = () => lines.locator('.tree-label').allTextContents()
  const shows = async expected => {
    // The host compiles its answers at the first requests, which takes some seconds.
    for (let tries = 0; String(await labels()) !== String(expected); tries++) {
      assert(tries < 300, `the tree shows ${await labels()}, and not ${expected}`)
      await page.waitForTimeout(100)
    }
  }
  const rows = count => page.waitForFunction(n => document.querySelectorAll('.table .rows .row').length === n, count)

  // The tree starts with the group of the source, which holds every item. A click on its triangle expands it.
  await shows(['data'])
  await lines.first().locator('.tree-twisty').click()
  const members = ['a.txt', 'b.txt', 'c.txt', 'run1', 'd.txt', 'e.txt', 'run2', 'top.txt']
  await shows(['data', ...members])
  assert.equal(await lines.first().locator('.tree-count').textContent(), '8')

  // The Right key expands the selected group, whose members show under it too, and the Left key collapses it.
  await lines.nth(4).click()
  await page.keyboard.press('ArrowRight')
  await shows(['data', ...members.slice(0, 4), 'a.txt', 'b.txt', 'c.txt', ...members.slice(4)])
  await page.keyboard.press('ArrowLeft')
  await shows(['data', ...members])
  await page.keyboard.press('ArrowRight')
  await lines.nth(11).waitFor()

  // A selection in the tree is the selection of the workspace, which the table shows.
  await lines.nth(5).click()
  await rows(1)
  await lines.nth(7).click({ modifiers: ['Shift'] })
  await rows(3)
  await page.keyboard.press('ArrowDown')
  await rows(1)
  assert.equal(await page.locator('.tree-line.selected .tree-label').textContent(), 'd.txt')

  // Typed letters select the next line whose label starts with them.
  await page.keyboard.type('to')
  await page.locator('.tree-line.selected[data-line="11"]').waitFor()

  await lines.nth(5).click()
  await lines.nth(7).click({ modifiers: ['ControlOrMeta'] })
  await rows(2)
  assert.deepEqual(await page.locator('.tree-line.selected .tree-label').allTextContents(), ['a.txt', 'c.txt', 'a.txt', 'c.txt'])

  if (process.env.SCREENSHOTS) {
    for (const colorScheme of ['dark', 'light']) {
      await page.emulateMedia({ colorScheme })
      await page.screenshot({ path: join(process.env.SCREENSHOTS, `tree-${colorScheme}.png`) })
    }
  }
  if (errors.length) throw new Error(errors.join('\n'))
  console.log('ok')
} finally {
  await browser.close()
  await vite.close()
  julia.kill('SIGKILL')
  rmSync(folder, { recursive: true, force: true })
}
