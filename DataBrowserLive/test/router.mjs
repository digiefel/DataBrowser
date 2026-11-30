// Starts `databrowser-web`, the router for pages in a browser, for the checks. A check opens the
// page of the client in a browser, and the page reaches the hosts through this router.

import { execFileSync, spawn } from 'node:child_process'
import { fileURLToPath } from 'node:url'

/**
 * Connect `page` and the check itself to the workspace in `folder`. `vite` loads the runtime client
 * of the page for the check. The router, and the terminal server that it starts, get the variables
 * `env`. The result is the runtime client, with `close`, which ends the router.
 */
export async function startRouter(page, folder, vite, env = {}) {
  const path = name => fileURLToPath(new URL(`../src-tauri/${name}`, import.meta.url))
  execFileSync('cargo', ['build', '--quiet', '--manifest-path', path('Cargo.toml'), '-p', 'databrowser-router', '-p', 'terminal-server'], { stdio: 'inherit' })
  const router = spawn(path('target/debug/databrowser-web'), ['0'], {
    stdio: ['ignore', 'pipe', 'inherit'],
    env: { ...process.env, DATABROWSER_WORKSPACE: folder, ...env },
  })
  // It prints its address once it listens.
  const url = await new Promise(resolve => router.stdout.on('data', text => resolve(String(text).match(/ws:\S+/)[0])))
  await page.addInitScript(url => (window.databrowser = url), url)
  const { connect } = await vite.ssrLoadModule('/src/runtime.ts')
  return { ...connect(url), close: () => router.kill() }
}
