// Does the work of the Rust side of the client for the checks, which show the shell in a
// browser: it connects to the socket of each host, sends each address to the host that owns it,
// and answers the five commands that the runtime client calls through `rust-side.ts`.

import { decode, encode } from '@msgpack/msgpack'
import { readFileSync } from 'node:fs'
import net from 'node:net'

/**
 * Serve `page`. A host is `{ prefix, file }`: the prefix of the addresses that it owns, and the
 * file where it writes the path of its socket. The result has `scan` and `request`, with which
 * a check reaches a host itself, and `close`.
 */
export async function rustSide(page, hosts) {
  // The address of each subscription, by its number, and the scans and requests without a reply, by their request number.
  const subscriptions = new Map()
  const pending = new Map()
  let requests = 0
  let closed = false
  const owner = address => hosts.filter(host => address.startsWith(host.prefix)).sort((a, b) => b.prefix.length - a.prefix.length)[0]

  // Each frame of a socket is a 4-byte little-endian length followed by one MessagePack map.
  const send = (host, message) => {
    if (!host.socket) return
    const map = encode(message)
    const length = Buffer.alloc(4)
    length.writeUInt32LE(map.length)
    host.socket.write(Buffer.concat([length, map]))
  }
  const receive = map => {
    const message = decode(map)
    if (message.op === 'revision') {
      for (const [id, address] of subscriptions) {
        if (address === message.address) page.evaluate(([id, revision]) => window.revision(id, revision), [id, message.revision]).catch(() => {})
      }
      return
    }
    const waiting = pending.get(message.request)
    pending.delete(message.request)
    if (message.op === 'error') waiting?.reject(new Error(message.message))
    else waiting?.resolve(map)
  }
  // Connect to a host, and again whenever it goes away. A new connection subscribes again to
  // every address, and sends again each scan and request without a reply.
  const connect = host => {
    if (closed) return
    let socket
    try {
      socket = net.createConnection(readFileSync(host.file, 'utf8'))
    } catch {
      return setTimeout(connect, 100, host)
    }
    let received = Buffer.alloc(0)
    socket.on('connect', () => {
      host.socket = socket
      for (const address of new Set(subscriptions.values())) if (owner(address) === host) send(host, { op: 'subscribe', address })
      for (const waiting of pending.values()) if (owner(waiting.message.address) === host) send(host, waiting.message)
    })
    socket.on('data', bytes => {
      received = Buffer.concat([received, bytes])
      while (received.length >= 4 && received.length >= 4 + received.readUInt32LE(0)) {
        const map = received.subarray(4, 4 + received.readUInt32LE(0))
        received = received.subarray(4 + map.length)
        receive(map)
      }
    })
    socket.on('error', () => {})
    socket.on('close', () => {
      host.socket = undefined
      setTimeout(connect, 100, host)
    })
  }
  hosts.forEach(connect)

  // The reply to a scan or to a request, as the bytes that the host sent.
  const ask = message => {
    message.request = ++requests
    send(owner(message.address), message)
    return new Promise((resolve, reject) => pending.set(message.request, { message, resolve, reject }))
  }
  await page.exposeFunction('rustSide', async (command, { id, address, part, value, name, arguments: args }) => {
    // A host sends the revision again at each `subscribe`, so a later subscriber of an address gets it too.
    if (command === 'subscribe') {
      subscriptions.set(id, address)
      send(owner(address), { op: 'subscribe', address })
    }
    if (command === 'unsubscribe') {
      const address = subscriptions.get(id)
      subscriptions.delete(id)
      if (![...subscriptions.values()].includes(address)) send(owner(address), { op: 'unsubscribe', address })
    }
    if (command === 'write') send(owner(address), { op: 'write', address, value })
    // The page gets the reply to a scan or to a request as base64 text.
    if (command === 'scan') return (await ask({ op: 'scan', address, ...part })).toString('base64')
    if (command === 'request') return (await ask({ op: 'request', address, name, arguments: args })).toString('base64')
    return null
  })
  return {
    scan: async (address, part = {}) => decode(await ask({ op: 'scan', address, ...part })),
    request: async (address, name, args = {}) => decode(await ask({ op: 'request', address, name, arguments: args })).result,
    close() {
      closed = true
      for (const host of hosts) host.socket?.destroy()
    },
  }
}
