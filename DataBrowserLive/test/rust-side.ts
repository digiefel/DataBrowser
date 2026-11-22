// Stands in for the Rust side of the client in a browser, where Tauri is absent: it answers the
// five commands of `src-tauri/src/main.rs` with `window.rustSide`, a function that
// rust-side.mjs gives the page and that reaches the sockets of the hosts from Node.

import { mockIPC } from '@tauri-apps/api/mocks'
import type { Channel } from '@tauri-apps/api/core'

declare global {
  interface Window {
    rustSide(command: string, args: unknown): Promise<any>
    revision(id: number, revision: number): void
  }
}

// The channel of each subscriber, by the number of its subscription.
const channels = new Map<number, Channel<number>>()
window.revision = (id, revision) => channels.get(id)?.onmessage(revision)

mockIPC(async (command, args: any) => {
  if (command === 'subscribe') {
    const id = channels.size + 1
    channels.set(id, args.onRevision)
    await window.rustSide(command, { id, address: args.address })
    return id
  }
  const reply = await window.rustSide(command, args)
  // The bytes of a reply cross from Node as base64 text.
  return command === 'read' || command === 'request' ? Uint8Array.from(atob(reply), character => character.charCodeAt(0)).buffer : reply
})
