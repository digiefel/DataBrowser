// Starts the desktop app DataBrowserLive for the checks, from its source, without opening a window: a
// check opens the page of the client in a browser, and the page reaches the terminals through the
// desktop app and the workspace through the Julia host.

import { spawn } from 'node:child_process'
import { mkdtempSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

/**
 * Connect `page` and the check itself to the Julia host at `host`, such as `ws://127.0.0.1:40123`,
 * and to a new desktop app DataBrowserLive, which gets the variables `env`. `vite` loads the runtime
 * client of the page for the check. The result is the runtime client, which sends the addresses
 * under `terminal/` to the desktop app, with `close`, which ends the desktop app, and `folder`, where
 * the desktop app keeps the snapshots of the terminals; a later desktop app with the same `folder`
 * finds them.
 */
export async function startProgram(page, host, env, vite, folder = mkdtempSync(join(tmpdir(), 'databrowser-terminals-'))) {
  const root = fileURLToPath(new URL('../../../..', import.meta.url))
  // Without DISPLAY, the desktop app opens no window and serves the terminals alone.
  const { DISPLAY, WAYLAND_DISPLAY, ...rest } = process.env
  const app = spawn('julia', ['--startup-file=no', '--threads=2', '--project=lib/DataBrowserLive', '-m', 'DataBrowserLive', '--folder', folder], {
    cwd: root,
    stdio: ['ignore', 'pipe', 'inherit'],
    env: { ...rest, ...env },
  })
  // It prints its address once it listens.
  const url = await new Promise(resolve => app.stdout.on('data', text => resolve(String(text).match(/ws:\S+/)[0])))
  await page.addInitScript(([host, url]) => {
    window.databrowser = host
    window.databrowserTerminals = url
  }, [host, url])
  const { connect, route } = await vite.ssrLoadModule('/src/runtime.ts')
  return { ...route(connect(host), connect(url)), close: () => app.kill(), folder, exited: new Promise(resolve => app.on('exit', resolve)) }
}
