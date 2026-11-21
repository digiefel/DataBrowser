// The runtime client: the runtime interface over a WebSocket, as renderers use it.
// The protocol is JSON text frames with a field `op`; a scan reply is one text frame followed by
// one binary frame, the batch as an Arrow IPC stream.

import { tableFromIPC, type Table } from 'apache-arrow'

/** The reply to a scan: the rows asked for, the revision they belong to, and the size of the whole table. */
export type Batch = { table: Table; revision: number; totalRows: number }

/** The part of a table to scan: rows `[first, last)`, counted from 0, and column names. */
export type Range = { rows?: [number, number]; columns?: string[] }

/** What a renderer uses to reach the workspace. Addresses come from the view it draws. */
export interface Runtime {
  /**
   * Call `f` when `address` has a new revision. `f` gets the newest revision only, and is not
   * called again until its previous call returned. The function returned stops the calls.
   */
  subscribe(address: string, f: (revision: number) => unknown): () => void
  /** Ask for a part of the table at `address`. */
  scan(address: string, range?: Range): Promise<Batch>
  /** Make a new revision of `address` with `value`. Nothing waits for the host. */
  write(address: string, value: unknown): void
}

type Subscriber = { f: (revision: number) => unknown; newest?: number; seen?: number; running: boolean }
type Scan = { message: object; resolve: (batch: Batch) => void; reject: (error: Error) => void }

/** Connect to the host at `url`, and connect again whenever the connection closes. */
export function connect(url: string): Runtime {
  let socket: WebSocket
  let requests = 0
  // The text frame of a scan reply, kept until its binary frame arrives.
  let header: { request: number; revision: number; totalRows: number } | undefined
  const scans = new Map<number, Scan>()
  const subscribers = new Map<string, Set<Subscriber>>()
  const revisions = new Map<string, number>()

  const send = (message: object) => {
    if (socket.readyState === WebSocket.OPEN) socket.send(JSON.stringify(message))
  }

  // Call a subscriber until it has seen the newest revision; revisions that arrive during a call replace each other.
  const run = async (subscriber: Subscriber) => {
    if (subscriber.running) return
    subscriber.running = true
    while (subscriber.seen !== subscriber.newest) {
      subscriber.seen = subscriber.newest
      try {
        await subscriber.f(subscriber.seen!)
      } catch (error) {
        console.error(error)
      }
    }
    subscriber.running = false
  }

  const receive = (data: string | ArrayBuffer) => {
    // A binary frame is the batch of the scan reply announced by the text frame before it.
    if (typeof data !== 'string') {
      const scan = header && scans.get(header.request)
      if (!header || !scan) return
      scans.delete(header.request)
      scan.resolve({ table: tableFromIPC(new Uint8Array(data)), revision: header.revision, totalRows: header.totalRows })
      return
    }
    const message = JSON.parse(data)
    if (message.op === 'scan') header = message
    if (message.op === 'error') {
      scans.get(message.request)?.reject(new Error(message.message))
      scans.delete(message.request)
    }
    if (message.op === 'revision') {
      revisions.set(message.address, message.revision)
      for (const subscriber of subscribers.get(message.address) ?? []) {
        subscriber.newest = message.revision
        run(subscriber)
      }
    }
    // TODO: keep the capabilities of the `hello` reply, so that a view can disable what the host lacks.
  }

  const open = () => {
    socket = new WebSocket(url)
    socket.binaryType = 'arraybuffer'
    socket.onmessage = event => receive(event.data)
    socket.onclose = () => setTimeout(open, 500)
    // A new connection may be a restarted host: subscribe again, redraw everything, and repeat the scans without a reply.
    socket.onopen = () => {
      header = undefined
      revisions.clear()
      send({ op: 'hello' })
      for (const [address, set] of subscribers) {
        for (const subscriber of set) subscriber.seen = undefined
        send({ op: 'subscribe', address })
      }
      for (const scan of scans.values()) send(scan.message)
    }
  }
  open()

  return {
    subscribe(address, f) {
      const subscriber: Subscriber = { f, running: false }
      const set = subscribers.get(address) ?? new Set()
      subscribers.set(address, set.add(subscriber))
      // The host sends the revision once for each address, so a later subscriber starts from the one already known.
      if (set.size === 1) send({ op: 'subscribe', address })
      else if (revisions.has(address)) {
        subscriber.newest = revisions.get(address)
        run(subscriber)
      }
      return () => {
        // A subscriber that stopped is never called again, even with a revision waiting.
        subscriber.newest = subscriber.seen
        set.delete(subscriber)
        if (set.size > 0 || subscribers.get(address) !== set) return
        subscribers.delete(address)
        revisions.delete(address)
        send({ op: 'unsubscribe', address })
      }
    },
    scan(address, range = {}) {
      const request = ++requests
      const message = { op: 'scan', request, address, ...range }
      return new Promise((resolve, reject) => {
        scans.set(request, { message, resolve, reject })
        send(message)
      })
    },
    // TODO: a write made while the host is away is lost.
    write(address, value) {
      send({ op: 'write', address, value })
    },
  }
}
