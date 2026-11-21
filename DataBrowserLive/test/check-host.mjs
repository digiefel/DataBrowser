// Checks the client against the Julia host: starts `examples/live.jl`, shows its table view in
// headless Chromium, and changes the selection in Julia. Run with `npm run test:host`.

import { chromium } from 'playwright'
import { createServer } from 'vite'
import { spawn } from 'node:child_process'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../..', import.meta.url))
const julia = spawn('julia', ['--project=.', '--threads=auto', '-i', 'examples/live.jl'], { cwd: root, stdio: ['pipe', 'pipe', 'inherit'] })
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

  // The table shows the three selected items.
  const rows = page.locator('.rows .row')
  await rows.nth(2).waitFor()

  // A selection made in Julia reaches the table without a request from the client.
  julia.stdin.write('select!(workspace, query_items(workspace)[1:1])\n')
  await page.waitForFunction(() => document.querySelectorAll('.rows .row').length === 1)

  if (errors.length) throw new Error(errors.join('\n'))
  console.log('ok')
} finally {
  await browser.close()
  await vite.close()
  julia.kill('SIGKILL')
}
