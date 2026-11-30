// Checks a terminal against the Julia host and the terminal server: starts `examples/live.jl` and
// the terminal server, opens a terminal with Alt+T in headless Chromium, types into it, floods it
// with output, reloads the page, and restarts the terminal server.
// Run with `npm test`. With a folder as argument, the check saves pictures of the terminal there.

import { chromium } from 'playwright'
import { createServer } from 'vite'
import { execFileSync, spawn } from 'node:child_process'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { strict as assert } from 'node:assert'
import { fileURLToPath } from 'node:url'
import { rustSide } from './rust-side.mjs'

const root = fileURLToPath(new URL('../..', import.meta.url))
const pictures = process.argv[2]
const folder = mkdtempSync(join(tmpdir(), 'databrowser-'))
const terminals = join(folder, 'databrowser.terminals')
const terminalSocket = join(folder, 'terminal.sock')
// The terminal server is built beside the client, and starts its processes in the repository. A
// terminal runs the shell of the user, which here is `sh` with a plain prompt.
const cargo = fileURLToPath(new URL('../src-tauri/Cargo.toml', import.meta.url))
execFileSync('cargo', ['build', '--quiet', '--manifest-path', cargo, '-p', 'terminal-server'], { stdio: 'inherit' })
const serve = () => spawn(fileURLToPath(new URL('../src-tauri/target/debug/terminal-server', import.meta.url)), ['--folder', terminals, '--socket', terminalSocket], { cwd: root, stdio: 'inherit', env: { ...process.env, SHELL: '/bin/sh', PS1: '$ ', ENV: '' } })
let server
const julia = spawn('julia', ['--project=examples', '--threads=auto', '-i', 'examples/live.jl', folder], { cwd: root, stdio: ['pipe', 'pipe', 'inherit'] })
const vite = await createServer({ root: fileURLToPath(new URL('..', import.meta.url)), logLevel: 'error', server: { port: 0, strictPort: false } })
const browser = await chromium.launch({ headless: true })
let rust
try {
  // The host prints the start of the path of its socket once it serves.
  const sockets = await new Promise(resolve => createInterface(julia.stdout).on('line', line => {
    const found = line.match(/Runtime interface at (.*)/)
    if (found) resolve(found[1])
  }))
  // The terminal server ends after 60 seconds without a client, and Julia can take longer to start.
  server = serve()
  await vite.listen()
  const page = await browser.newPage({ viewport: { width: 1400, height: 900 }, deviceScaleFactor: 2, colorScheme: 'dark' })
  const errors = []
  page.on('pageerror', error => errors.push(String(error)))
  rust = await rustSide(page, [
    { prefix: '', path: `${sockets}-host.sock` },
    { prefix: 'terminal/', path: terminalSocket },
  ])
  await page.goto(`${vite.resolvedUrls.local[0]}test/index.html`)
  // Alt+T opens a new terminal, whose address is in the layout.
  await page.waitForSelector('db-window')
  await page.keyboard.press('Alt+T')
  let address
  while (!address) {
    const layout = JSON.parse((await rust.read('layout').catch(() => ({ text: 'null' }))).text ?? 'null')
    const views = layout ? JSON.stringify(layout).match(/"view":"(terminal\/[^"]+)"/) : null
    address = views?.[1]
    if (!address) await page.waitForTimeout(100)
  }

  // What the process printed since the position `from`, once it holds `text`.
  const printed = async (text, from = 0) => {
    for (let tries = 0; tries < 300; tries++) {
      const all = []
      for (let at = from; ; ) {
        const reply = await rust.read(`${address}/output`, { range: [at, at + (1 << 22)] }).catch(() => ({ bytes: [], range: [at, at] }))
        if (!reply.bytes.length) break
        all.push(Buffer.from(reply.bytes))
        at = reply.range[1]
      }
      const output = Buffer.concat(all).toString()
      if (output.includes(text)) return output
      await page.waitForTimeout(100)
    }
    throw new Error(`the terminal never printed ${text}`)
  }
  const total = async () => (await rust.read(`${address}/output`, { range: [0, 0] })).total
  // The picture of the terminal, once two pictures in a row are the same.
  const canvas = page.locator('.terminal canvas')
  const picture = async name => {
    for (let before = '', tries = 0; tries < 300; tries++) {
      const png = await canvas.screenshot()
      if (png.toString('base64') === before) {
        if (pictures && name) writeFileSync(join(pictures, `${name}.png`), await page.screenshot())
        return before
      }
      before = png.toString('base64')
      await page.waitForTimeout(100)
    }
    throw new Error('the terminal paints no steady picture')
  }
  // Type a command, and wait for the text that it prints.
  const run = async (command, text, from = 0) => {
    await page.keyboard.type(command)
    await page.keyboard.press('Enter')
    return printed(text, from)
  }

  // The window that shows the terminal starts its process. A key of the shell works in a
  // terminal: Alt+Z zooms the window. The other keys reach the process, and the terminal draws what it prints.
  await canvas.click()
  await printed('$ ')
  const empty = await picture()
  // A window of another size gives the terminal its rows and columns: first the zoomed window, then a smaller page.
  const size = async () => (await rust.read(`${address}/size`)).fields.map(field => field.value).join(' ')
  const resized = async from => {
    for (let tries = 0; (await size()) === from; tries++) {
      assert(tries < 300, 'the terminal keeps its size')
      await page.waitForTimeout(100)
    }
    return size()
  }
  const small = await size()
  await page.keyboard.press('Alt+Z')
  await page.waitForFunction(() => document.querySelectorAll('db-window:not([hidden])').length === 1)
  const zoomed = await resized(small)
  await run("echo hel''lo", 'hello')
  assert.notEqual(await picture('1-echo'), empty)
  await page.setViewportSize({ width: 1100, height: 700 })
  await run('stty size', await resized(zoomed))
  await picture('2-resized')
  await page.setViewportSize({ width: 1400, height: 900 })

  if (pictures) {
    await run('clear; CLICOLOR_FORCE=1 ls -lG', 'Project.toml')
    await picture('3-ls')
    await run('clear; git log --oneline --graph --color -n 45 | cat', '$ ', await total())
    await picture('4-git-log')
    await page.keyboard.type('vim -u DEFAULTS CLAUDE.md\n')
    await page.waitForTimeout(1500)
    await page.keyboard.type('/Writing\n')
    await picture('5-vim')
    await page.keyboard.type(':q!\n')
    await page.keyboard.type('top -o cpu\n')
    await page.waitForTimeout(2500)
    writeFileSync(join(pictures, '6-top.png'), await page.screenshot())
    await page.keyboard.type('q')
  }

  // 50 MB of output: the page keeps answering while it reads them, and its memory stays bounded.
  const processes = await (await browser.newBrowserCDPSession()).send('SystemInfo.getProcessInfo')
  const memory = () => processes.processInfo.filter(info => info.type === 'renderer').map(info => Number(execFileSync('ps', ['-o', 'rss=', '-p', String(info.id)]) || 0) / 1024)
  const idle = Math.max(...memory())
  await page.evaluate(() => {
    window.worst = 0
    let last = performance.now()
    setInterval(() => {
      const now = performance.now()
      window.worst = Math.max(window.worst, now - last - 10)
      last = now
    }, 10)
  })
  const start = await total()
  const started = Date.now()
  let peak = 0
  await page.keyboard.type('clear; yes "The quick brown fox jumps over the lazy dog" | head -c 50000000; echo flood do\'\'ne\n')
  while ((await total()) < start + 50_000_000) {
    peak = Math.max(peak, ...memory())
    await page.waitForTimeout(200)
  }
  const produced = Date.now() - started
  await picture('7-flood')
  const drawn = Date.now() - started
  await run("echo after the flo''od", 'after the flood', await total())
  await picture()
  const worst = await page.evaluate(() => window.worst)
  // The memory after the flood is measured once the page has freed what it no longer uses.
  await (await page.context().newCDPSession(page)).send('HeapProfiler.collectGarbage')
  console.log(`50 MB of output: printed in ${produced} ms, drawn to the end ${drawn} ms after the start; longest pause of the page ${Math.round(worst)} ms; memory of the page ${Math.round(idle)} MB before, ${Math.round(peak)} MB at most during, ${Math.round(Math.max(...memory()))} MB after`)
  assert(worst < 500, `the page paused for ${worst} ms`)

  // A page that loads again shows the same terminal: the same process, with its output.
  const shell = (await run("echo pid $$ o''f the shell", 'of the shell', await total())).match(/pid (\d+) of the shell/)[1]
  await page.reload()
  await canvas.click()
  assert.notEqual(await picture('8-reloaded'), empty)
  assert((await run("echo pid $$ ag''ain", 'again', await total())).includes(`pid ${shell} again`))

  // A terminal server that starts again does not hold the terminal. The page starts it: a new
  // process prints after the old output.
  const old = await total()
  await rust.request('terminal/', 'server.stop')
  await new Promise(resolve => server.on('exit', resolve))
  server = serve()
  while ((await rust.read(`${address}/status`)).fields.find(field => field.name === 'state').value !== 'running') await page.waitForTimeout(100)
  const next = (await run("echo pid $$ o''f the new shell", 'of the new shell', old)).match(/pid (\d+) of the new shell/)[1]
  assert.notEqual(next, shell)
  assert((await printed('again', old - 200)).includes(`pid ${shell} again`))
  await picture('9-server-restarted')

  if (errors.length) throw new Error(errors.join('\n'))
  console.log('ok')
} finally {
  rust?.close()
  await browser.close()
  await vite.close()
  // SIGTERM lets Julia remove its socket and its temporary folders. The socket of the terminal
  // server is in the folder of the check.
  if (julia.kill()) await new Promise(resolve => julia.on('exit', resolve))
  if (server?.kill('SIGKILL')) await new Promise(resolve => server.on('exit', resolve))
  rmSync(folder, { recursive: true, force: true })
}
