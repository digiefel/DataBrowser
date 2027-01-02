// Opens the web client in headless Chromium on a Julia host of its own, for the checks.

import { chromium } from 'playwright'
import { createServer } from 'vite'
import { spawn } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../../../..', import.meta.url))

// The time that one step of a check may take, in milliseconds.
const LIMIT = 60000

/**
 * Stop the process `julia`. SIGTERM lets Julia remove its socket and its temporary folders. Julia can
 * hang while it prints the stacks of its threads at SIGTERM, if one of them is compiling, so SIGKILL
 * ends it after 10 s.
 */
export async function stop(julia) {
  const ended = new Promise(resolve => julia.on('exit', resolve))
  if (!julia.kill()) return
  const kill = setTimeout(() => julia.kill('SIGKILL'), 10000)
  await ended
  clearTimeout(kill)
}

// A plot draws with WebGPU. On Linux, SwiftShader, Chromium's own implementation of a GPU on the
// processor, draws it, so that the check also runs on a machine without a GPU. Elsewhere the GPU draws,
// in the full Chromium without a window, because its headless shell has no WebGPU there.
export const openBrowser = () => chromium.launch(process.platform === 'linux'
  ? { headless: true, args: ['--enable-unsafe-webgpu', '--enable-features=Vulkan', '--use-vulkan=swiftshader', '--use-angle=swiftshader', '--ignore-gpu-blocklist', '--enable-unsafe-swiftshader'] }
  : { channel: 'chromium', headless: true, args: ['--enable-unsafe-webgpu'] })

/**
 * Start the Julia host `script`, a file of this folder, and open the web client on it, in a browser with the
 * options `device`, such as the size of its window or a phone from Playwright's `devices`. A phone gets no
 * terminals. The project of the host is a new temporary folder.
 */
export async function openApp(script, device = { viewport: { width: 1200, height: 800 } }) {
  const folder = mkdtempSync(join(tmpdir(), 'databrowser-'))
  const julia = spawn('julia', ['--project=examples', '--threads=auto', '-i', `lib/DataBrowserLive/web/test/${script}`, folder], {
    cwd: root,
    stdio: ['pipe', 'pipe', 'inherit'],
  })
  const vite = await createServer({ root: fileURLToPath(new URL('..', import.meta.url)), logLevel: 'error', server: { port: 0, strictPort: false } })
  const browser = await openBrowser()
  const close = async () => {
    await browser.close()
    await vite.close()
    await stop(julia)
    rmSync(folder, { recursive: true, force: true })
  }

  // The host prints the address of the desktop app, which holds the terminals, and then its own once it serves.
  const output = createInterface(julia.stdout)
  let terminals
  const url = await new Promise((resolve, reject) => {
    julia.on('exit', code => reject(new Error(`the Julia host stopped with the code ${code}`)))
    output.on('line', line => {
      terminals ??= line.match(/Terminals at (.*)/)?.[1]
      const found = line.match(/Runtime interface at (.*)/)
      if (found) resolve(found[1])
    })
  })
  await vite.listen()
  const page = await browser.newPage({ ...device, colorScheme: 'light' })
  page.setDefaultTimeout(15000)
  const errors = []
  page.on('pageerror', error => errors.push(String(error)))
  page.on('console', message => message.type() === 'error' && errors.push(message.text()))
  // The page connects to the host and to the desktop app at the addresses that these variables hold.
  await page.addInitScript(([url, terminals]) => {
    window.databrowser = url
    window.databrowserTerminals = terminals
  }, [url, device.isMobile ? undefined : terminals])
  await page.goto(vite.resolvedUrls.local[0])
  await page.locator('db-window').first().waitFor()

  // The runtime client of the check itself, which reads and writes the addresses of the workspace.
  const { connect, route } = await vite.ssrLoadModule('/src/runtime.ts')
  const client = route(connect(url), connect(terminals))
  // A write before the connection is open is lost, and a read waits for the connection.
  await client.read('status')
  // A write that the host refuses fails the step, which would otherwise go on with the old value.
  const write = async (address, value) => {
    const refused = await client.write(address, value)
    if (refused) throw new Error(`the host refused the write to ${address}: ${refused}`)
  }
  const rt = { ...client, write }
  return { page, rt, julia, output, folder, errors, close, ...helpers(page, rt) }
}

function helpers(page, rt) {
  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))
  // The window with the id `id` in the layout, such as the id `w-tree` that the host gives a new view `tree`.
  const window = id => page.locator(`db-window[data-id="${id}"]`)
  const until = async (value, accept, what) => {
    let last
    for (const end = Date.now() + 15000; Date.now() < end; await sleep(50)) {
      last = await value()
      if (accept(last)) return last
    }
    throw new Error(`${what}: ${JSON.stringify(last)}`)
  }
  return {
    window,
    /** Read `value` again until `accept` takes it, and return it. */
    until,
    /** The place and the size of the element that `locator` finds. A view that draws its content again has no such element for a moment. */
    box: locator => until(() => locator.boundingBox(), found => found, `no element for ${locator}`),
    /** Give the window `id` the keyboard focus, by a click on the middle of its title bar, which has no button. */
    focus: async id => {
      const box = await window(id).locator('header').first().boundingBox()
      await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2)
      await page.locator(`db-window.focused[data-id="${id}"]`).waitFor()
    },
    /** Type `text` in the open picker, and take the first choice. */
    choose: async text => {
      await page.locator('db-picker input').waitFor()
      await page.keyboard.type(text)
      await page.keyboard.press('Enter')
      await page.locator('db-picker').waitFor({ state: 'detached' })
    },
    /** The value at `address` in the workspace, or `undefined` when it has none. */
    value: address => rt.read(address).then(reply => reply.text ?? (reply.table ? reply.table.toArray().map(row => row.toJSON()) : reply.values ?? reply.value ?? reply), () => undefined),
  }
}

/**
 * Run each step of `steps`, a function by the name of what it checks, in order. A step that fails,
 * takes longer than LIMIT, or causes an error in the page does not stop the later ones. `clean`,
 * when given, runs after a failed step. `close` then ends the app, and the check fails when a step did.
 */
export async function run({ errors, close, page }, steps, clean = async () => {}) {
  const only = process.argv[2]
  let failures = 0
  for (const [name, step] of Object.entries(steps)) {
    if (only && !name.includes(only)) continue
    let timer
    try {
      await Promise.race([step(), new Promise((_, reject) => (timer = setTimeout(() => reject(new Error('the step takes too long')), LIMIT)))])
      if (errors.length) throw new Error(errors.join('\n'))
      console.log(`ok      ${name}`)
    } catch (error) {
      failures++
      console.log(`FAILED  ${name}\n${error.stack}`)
      if (process.env.PICTURES) await page.screenshot({ path: join(process.env.PICTURES, `${name}.png`) })
      // An open menu or picker would take the keys of the next step.
      await page.keyboard.press('Escape')
      await clean()
    } finally {
      clearTimeout(timer)
      errors.length = 0
    }
  }
  await close()
  // The runtime client would otherwise connect again without end.
  process.exit(failures ? 1 : 0)
}
