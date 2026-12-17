// Download libghostty-vt, the terminal emulator of Ghostty, as the WebAssembly file that
// `src/ghostty.ts` loads. `npm install` runs this script. The file is a release of the Ghostty
// project, and this script accepts it only with the SHA-256 below.

import { createHash } from 'node:crypto'
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

const url = 'https://release.files.ghostty.org/libghostty-vt/1.0.1/ghostty-vt-1.0.1-small.wasm'
const sha256 = 'e226900d2126faab515668e5400b69fc78ba3d99aaf9525b325f79707b29bf01'
const file = fileURLToPath(new URL('src/ghostty-vt.wasm', import.meta.url))
const matches = bytes => createHash('sha256').update(bytes).digest('hex') === sha256

if (!existsSync(file) || !matches(readFileSync(file))) {
  const reply = await fetch(url)
  if (!reply.ok) throw new Error(`${url}: ${reply.status}`)
  const bytes = Buffer.from(await reply.arrayBuffer())
  if (!matches(bytes)) throw new Error(`${url} does not have the SHA-256 ${sha256}`)
  writeFileSync(file, bytes)
}
