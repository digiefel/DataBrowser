// Starts the program DataBrowserLive for the checks, from its source, without opening a window: a
// check opens the page of the client in a browser, and the page reaches the terminals through the
// program and the workspace through the Julia host.

import { spawn } from 'node:child_process'
import { mkdtempSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

/**
 * Connect `page` and the check itself to the Julia host at `host`, such as `ws://127.0.0.1:40123`,
 * and to a new program DataBrowserLive, which gets the variables `env`. `vite` loads the runtime
 * client of the page for the check. The result is the runtime client, which sends the addresses
 * under `terminal/` to the program, with `close`, which ends the program.
 */
export async function startProgram(page, host, env, vite) {
  const root = fileURLToPath(new URL('../..', import.meta.url))
  const folder = mkdtempSync(join(tmpdir(), 'databrowser-terminals-'))
  // Without DISPLAY, the program opens no window and serves the terminals alone.
  const { DISPLAY, WAYLAND_DISPLAY, ...rest } = process.env
  const program = spawn('julia', ['--startup-file=no', '--threads=2', '--project=DataBrowserLive/program', '-m', 'DataBrowserLive', '--folder', folder], {
    cwd: root,
    stdio: ['ignore', 'pipe', 'inherit'],
    env: { ...rest, ...env },
  })
  // It prints its address once it listens.
  const url = await new Promise(resolve => program.stdout.on('data', text => resolve(String(text).match(/ws:\S+/)[0])))
  await page.addInitScript(([host, url]) => {
    window.databrowser = host
    window.databrowserTerminals = url
  }, [host, url])
  const { connect, route } = await vite.ssrLoadModule('/src/runtime.ts')
  return { ...route(connect(host), connect(url)), close: () => program.kill() }
}
