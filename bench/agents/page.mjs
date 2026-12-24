// The page of DataBrowserLive in a browser without a window, for `attempt.jl`, which sends one command a line and waits
// for one line of JSON:
//
//     node page.mjs <address of the runtime interface> <folder with the mods of the project>
//
//     box w-field                          {"x":4,"y":31,"width":992,"height":665}    where the window draws its view
//     picture <file>.png                   {}
//     changed w-field                      0.31  the share of the pixels of the view that changed since the last `changed`
//     down 200 300 / move 210 280 / up     {}    the mouse, in pixels of the page
//     errors                               ["TypeError: ..."]    every error since the start
import { createServer } from '../../lib/DataBrowserLive/web/node_modules/vite/dist/node/index.js'
import { chromium } from '../../lib/DataBrowserLive/web/node_modules/playwright/index.mjs'
import { readFileSync, statSync } from 'node:fs'
import { extname, join, resolve } from 'node:path'
import { createInterface } from 'node:readline'
import { fileURLToPath } from 'node:url'

const [url, folder] = process.argv.slice(2)
const mods = resolve(folder)
const TYPES = { '.js': 'text/javascript', '.mjs': 'text/javascript', '.html': 'text/html', '.css': 'text/css', '.svg': 'image/svg+xml', '.png': 'image/png', '.wasm': 'application/wasm' }

// The desktop app serves the folder `mods` of the project at `/mods/`, and so does this server.
const serveMods = {
  name: 'serve-mods',
  configureServer: server => {
    server.middlewares.use('/mods/', (request, response, next) => {
      const file = join(mods, decodeURIComponent(request.url.split('?')[0]))
      if (!file.startsWith(mods) || !statSync(file, { throwIfNoEntry: false })?.isFile()) return next()
      response.setHeader('Access-Control-Allow-Origin', '*')
      response.setHeader('Content-Type', TYPES[extname(file)] ?? 'application/octet-stream')
      response.end(readFileSync(file))
    })
  },
}
const vite = await createServer({ root: fileURLToPath(new URL('../../lib/DataBrowserLive/web', import.meta.url)), logLevel: 'error', server: { port: 0, strictPort: false }, plugins: [serveMods] })
await vite.listen()
// On Linux, SwiftShader draws on the processor, so that figures also show on a machine without a graphics card. CHROMIUM
// may give the path of another Chromium than the one of Playwright.
const browser = await chromium.launch({
  headless: true,
  executablePath: process.env.CHROMIUM,
  args: ['--enable-unsafe-webgpu', ...(process.platform === 'linux' ? ['--enable-features=Vulkan', '--use-vulkan=swiftshader', '--use-angle=swiftshader', '--ignore-gpu-blocklist', '--enable-unsafe-swiftshader'] : [])],
})
const page = await browser.newPage({ viewport: { width: 1000, height: 750 }, colorScheme: 'light' })
page.setDefaultTimeout(30000)
const errors = []
page.on('pageerror', error => errors.push(String(error)))
// Vite has no icon for the page, which Chromium asks for by itself.
page.on('console', message => message.type() === 'error' && !message.location().url.endsWith('/favicon.ico') && errors.push(message.text() + ' ' + message.location().url))
await page.addInitScript(url => window === top && (window.databrowser = url), url)
await page.goto(vite.resolvedUrls.local[0])

// The share of the pixels that differ between two pictures of one size, by more than 24 of 255 in one color.
async function share(pictures) {
  const [a, b] = await Promise.all(pictures.map(async picture => {
    const image = await createImageBitmap(await (await fetch('data:image/png;base64,' + picture)).blob())
    const pen = new OffscreenCanvas(image.width, image.height).getContext('2d')
    pen.drawImage(image, 0, 0)
    return pen.getImageData(0, 0, image.width, image.height).data
  }))
  let count = 0
  for (let k = 0; k < a.length; k += 4) if ([0, 1, 2].some(c => Math.abs(a[k + c] - b[k + c]) > 24)) count++
  return count / (a.length / 4)
}

let last
const commands = {
  box: async id => {
    const body = page.locator(`db-window[data-id="${id}"] > header + div`)
    await body.waitFor()
    return body.boundingBox()
  },
  picture: path => page.screenshot({ path }).then(() => ({})),
  changed: async id => {
    const before = last
    last = (await page.locator(`db-window[data-id="${id}"] > header + div`).screenshot()).toString('base64')
    return before === undefined ? 1 : page.evaluate(share, [before, last])
  },
  down: (x, y) => page.mouse.move(+x, +y).then(() => page.mouse.down()).then(() => ({})),
  move: (x, y) => page.mouse.move(+x, +y).then(() => ({})),
  up: () => page.mouse.up().then(() => ({})),
  errors: () => errors,
}
for await (const line of createInterface(process.stdin)) {
  const [name, ...values] = line.split(' ')
  try {
    console.log(JSON.stringify(await commands[name](...values)))
  } catch (error) {
    console.log(JSON.stringify({ error: String(error) }))
  }
}
await browser.close()
await vite.close()
process.exit()
