// The runtime client: the runtime interface as renderers use it. Under it are two WebSockets: one
// to the Julia host, which owns the workspace, and one to the desktop app DataBrowserLive, which owns
// the terminals. `route` sends each address to the one that owns it:
//
//     renderers ── rt.subscribe, rt.read, ──▶ route ──┬──▶ WebSocket ──▶ Julia host
//                  rt.write, rt.request, rt.open      └──▶ WebSocket ──▶ desktop app (terminal/…)
//
// `docs/runtime-interface.md` describes the messages. A reply is the MessagePack map that the
// host or the desktop app sent.

import { decode as unpack, encode as pack } from '@msgpack/msgpack'
import { tableFromIPC, type Table } from 'apache-arrow'
import type { Sketch } from './sketch'

/** A range `[first, last)`, counted from 0, with an optional step. */
export type Span = [number, number] | [number, number, number]

/**
 * The part of a value to read, in the terms of its kind; a part left out is the whole. `mime` asks
 * for a representation of the value in place of a part. A piece of a value, such as the data of an
 * item, has an address of its own: see `at`.
 */
export type Part = {
  /** For a table that is data: a range of its rows. */
  rows?: Span
  /** For a table or a list: the names of the columns. */
  columns?: string[]
  /** For an array: a range for each dimension, where null is the whole dimension. */
  ranges?: (Span | null)[]
  /** For a list, such as the inbox, the errors or the items of an input: the positions of the entries to give. For a text or bytes: a range of bytes. */
  range?: Span
  /** For a structure: a range of its fields. */
  fields?: Span
  mime?: string
  /** The kind to cast the value to before the part is taken, such as `table` or `array`. */
  as?: string
}

/**
 * Values for states of a view, for one read of its output, such as `{ range: [0, 40] }` for
 * the first 40 items of a tree, or `group`, the id of a group whose members a tree gives.
 */
export type State = Record<string, unknown>

/** A field of a structure: its name, the kind and a summary of its value, and the value itself when it is a scalar or a short text. */
export type Field = { name: string; kind: string; summary: string; value: unknown }

/**
 * How a data view shows a value, which a read of what a data view shows of an item gives beside the
 * part: `view`, the name of the data view with its modules; `type`, the name of the type of the
 * value; `views`, the data views that a SmartView can choose for the value; `itself`, whether the
 * output is the value itself, so that a selected row is a row of the value; and `state`, the data
 * view with the value of each of its states, such as `expanded`.
 */
export type Shown = { view: string; type: string; views: string[]; itself: boolean; state: Record<string, unknown>; line: string | null; sketch: Sketch | null }

/**
 * The reply to a read. `kind` says what kind of value the reply holds, and so which fields it has.
 * `working` tells that a later value is on its way, and a new revision then follows. A value
 * also has `type`, the name of its Julia type, and `representations`, the MIME types that it
 * can be shown as.
 */
export type Reply = { revision: number; working: boolean; type?: string; representations?: string[]; shown?: Shown } & (
  | { kind: 'table' | 'items' | 'views'; table: Table; total: number; columns?: string[] }
  /** When the code of a view runs, `continuous` or `single`, and whether the view shows everything that changed: `current`, `behind` or `running`. */
  | { kind: 'run'; mode: string; state: string }
  /** What the view shows, as the method `output(workspace, view)` of its type returns it. */
  | { kind: 'output'; output: any }
  /** The elements in `values`, the first dimension running fastest; `shape` is the size of the part, and `size` of the whole array. With `json`, each element is JSON text. */
  | { kind: 'array'; values: ArrayLike<unknown>; json: boolean; shape: number[]; size: number[]; ranges: number[][] }
  | { kind: 'text'; text: string; range: [number, number]; total: number }
  /**
   * `start` is the first byte that an output of a terminal still keeps, and `rows` and `columns` the
   * size of the terminal when it printed these bytes. With `resized`, the size changes after them.
   */
  | { kind: 'bytes'; bytes: Uint8Array; range: [number, number]; total: number; start?: number; rows?: number; columns?: number; resized?: boolean }
  /** The state of a terminal emulator that libghostty-vt saved, which ends at the position `position` of the output. */
  | { kind: 'snapshot'; bytes: Uint8Array; position: number }
  | { kind: 'scalar'; value: unknown }
  | { kind: 'failure'; message: string }
  | { kind: 'structure'; fields: Field[]; total: number }
  /** For each subitem of an item, its id, and for each dimension of the data, the positions that it holds, as sorted ranges. */
  | { kind: 'subitems'; subitems: { id: string; indices: Span[][] }[] }
  | { kind: 'representation'; mime: string; bytes: Uint8Array }
  /** A view as saved in `databrowser.toml`, which the request `view.add` takes back. */
  | { kind: 'view'; view: Record<string, unknown> }
)

/**
 * The address that continues from `address` into its value by `words`, each a name of a field, a
 * key of a dictionary, a column, the number of an element or the id of an item, such as
 * `at('items/<item id>', 'data', 'x')`. A word may hold any character: `/` and `%` are written as `%2F`
 * and `%25`, as `encodeURIComponent` writes them.
 */
export const at = (address: string, ...words: string[]) => [address, ...words.map(encodeURIComponent)].join('/')

/** What the view at `address` shows, `views/<view id>/output`, with the values `state` in place of those of its states. */
export async function output(rt: Runtime, address: string, state: State): Promise<any> {
  const reply = await rt.read(address, state as Part)
  return reply.kind === 'output' ? reply.output : undefined
}

/**
 * The reply to a read, from the fields of the message of the host, where a binary field holds
 * bytes. `tables` lists the path to each table of the reply, an Arrow IPC stream, such as
 * `['table']` or `['output', 'cells']`. The elements of an array arrive as a table of one column.
 */
export function decode(message: Record<string, any>): Reply {
  for (const path of message.tables ?? []) {
    const parent = path.slice(0, -1).reduce((value: any, step: string | number) => value[step], message)
    parent[path[path.length - 1]] = tableFromIPC(parent[path[path.length - 1]])
  }
  delete message.tables
  if (message.kind === 'array') {
    const values = message.values as Table
    message.json = values.schema.fields[0].metadata.has('json')
    message.values = values.getChildAt(0)!.toArray()
  }
  return message as Reply
}

/**
 * The whole value of a reply that holds a small value, such as a state of a view: a number, a
 * text, a list, or an object with the fields of a structure.
 */
export function whole(reply: Reply): any {
  if (reply.kind === 'scalar') return reply.value
  if (reply.kind === 'text') return reply.text
  if (reply.kind === 'array') return reply.json ? Array.from(reply.values, value => JSON.parse(String(value))) : Array.from(reply.values, value => (typeof value === 'bigint' ? Number(value) : value))
  if (reply.kind === 'structure') return Object.fromEntries(reply.fields.map(field => [field.name, field.value]))
  return undefined
}

/** A message between the host part of a view and a window that shows it: the name of its type in Julia, and its fields. */
export type Message = { type: string; fields: any }

/** A window of this client in the host. */
export interface Window {
  /** Send the host part of the view a message. The promise gives the error of the host, or `undefined` once the host has handled it. */
  send(type: string, fields?: Record<string, unknown>): Promise<string | undefined>
  close(): void
}

const wait = (ms: number) => new Promise<void>(resolve => setTimeout(resolve, ms))

/** What a renderer uses to reach the workspace. Addresses come from the view it draws. */
export interface Runtime {
  /**
   * Call `f` when `address` has a new revision. `f` gets the newest revision only, and is not
   * called again until its previous call returned. The
   * function returned stops the calls. If the host refuses the address, `refused` gets its message.
   */
  subscribe(address: string, f: (revision: number) => unknown, refused?: (message: string) => void): () => void
  /** Ask for a part of the value at `address`. */
  read(address: string, part?: Part): Promise<Reply>
  /**
   * Make a new revision of `address` with `value`. The promise gives the message of the host when it
   * refuses the value, such as a setting that is no size, and `undefined` once it has it. A view
   * that ignores the promise does not wait for the host.
   */
  write(address: string, value: unknown): Promise<string | undefined>
  /**
   * Open a window on the view `view`. `receive` gets each message of the host part of the view, in order, and the next one once its call has ended. `begin`, if given, sends the first messages of the
   * window, and runs again after a lost connection, because the host closes the windows of a client that left.
   */
  open(view: string, receive: (message: Message) => unknown, begin?: (window: Window) => void): Window
  /** Ask the host that owns `address` to do what `name` names, such as `terminal.start`, and give its result. */
  request(address: string, name: string, args?: Record<string, unknown>): Promise<any>
}

// The client checks the connection when nothing arrived for `QUIET` milliseconds, and then waits `ANSWER`
// milliseconds for the answer before it opens a second connection. It gives up the first one after `LATE` milliseconds more:
// on a slow network, the part of a large answer that travels before the answer to `ping` can take that long.
const QUIET = 5000
const ANSWER = 3000
const LATE = 5000

/**
 * The runtime interface of the server at `url`, such as `ws://127.0.0.1:40123`: a Julia host or the desktop app DataBrowserLive.
 * After the connection ends, it connects again every 200 ms, and sends again the subscriptions
 * and each read and request without a reply.
 *
 * A connection can also go silent without an end, for example when a phone sleeps or changes to another
 * network. The browser may notice that only after minutes, so while the user sees the web client, `connect` asks
 * the server for a sign of life, the message `ping`. Without an answer, it opens a second connection:
 *
 *     ping, no answer ──┬── the second connection opens ──▶ the first one is dead, use the second
 *                       ├── the first one answers late ───▶ the server was busy, close the second
 *                       └── neither ──────────────────────▶ try again
 *
 * `answers` is called with false when the server stops answering, and with true when it answers again.
 */
export function connect(url: string, answers?: (now: boolean) => void): Runtime {
  let socket: WebSocket
  // When the last message arrived, and whether the server answers as far as `answers` knows.
  let heard = performance.now()
  let answering = true
  const tell = (now: boolean) => {
    if (now !== answering) answers?.((answering = now))
  }
  let count = 0
  // Each subscription, read and request without a reply, by its number: its message, and the
  // function that takes each answer.
  const open = new Map<number, { message: Uint8Array<ArrayBuffer>; answer: (reply: any) => void; begin?: () => void }>()
  // Each write without an answer, by its number. A write made while the host is away is lost, so
  // it is not sent again.
  const writes = new Map<number, (refused: string | undefined) => void>()
  // The parts of each answer that is still arriving, by the same number.
  const parts = new Map<number, Uint8Array[]>()

  const send = (message: Uint8Array<ArrayBuffer>) => {
    if (socket.readyState === WebSocket.OPEN) socket.send(message)
  }
  const start = (message: Record<string, unknown>, answer: (reply: any) => void, begin?: () => void) => {
    const id = ++count
    const bytes = pack({ ...message, id }, { ignoreUndefined: true })
    open.set(id, { message: bytes, answer, begin })
    send(bytes)
    return id
  }
  const ask = (message: Record<string, unknown>) =>
    new Promise<any>((resolve, reject) => {
      const id = start(message, reply => {
        open.delete(id)
        // A read or a request that fails rejects with the message of the host.
        if (reply.op === 'error') reject(new Error(reply.message))
        else resolve(reply)
      })
    })

  const again = () => {
    tell(false)
    setTimeout(join, 200)
  }
  // Use the connection `next`, which is open, from now on.
  const use = (next: WebSocket) => {
    socket = next
    socket.binaryType = 'arraybuffer'
    socket.onmessage = receive
    socket.onclose = again
    heard = performance.now()
    tell(true)
    parts.clear()
    for (const settle of writes.values()) settle('The connection to the host closed before it answered')
    writes.clear()
    for (const { message, begin } of open.values()) {
      socket.send(message)
      begin?.()
    }
  }
  const join = () => {
    const next = (socket = new WebSocket(url))
    next.onopen = () => use(next)
    next.onclose = again
  }
  const receive = ({ data }: MessageEvent) => {
    heard = performance.now()
    tell(true)
    const id = new DataView(data).getUint32(0, true)
    const part = new Uint8Array(data, 5)
    const arrived = parts.get(id) ?? []
    arrived.push(part)
    if (!new Uint8Array(data)[4]) return void parts.set(id, arrived)
    parts.delete(id)
    let bytes = part
    if (arrived.length > 1) {
      bytes = new Uint8Array(arrived.reduce((sum, part) => sum + part.length, 0))
      let at = 0
      for (const part of arrived) {
        bytes.set(part, at)
        at += part.length
      }
    }
    const reply = unpack(bytes) as any
    const written = writes.get(id)
    if (written) {
      writes.delete(id)
      written(reply?.op === 'error' ? String(reply.message) : undefined)
    } else open.get(id)?.answer(reply)
  }
  join()

  // TODO: a write made while the host or the desktop app is away is lost.
  // TODO: keep the capabilities of the `hello` reply, so that a view can disable what the host lacks.
  const write = (address: string, value: unknown, window?: number) =>
    new Promise<string | undefined>(settle => {
      const id = ++count
      writes.set(id, settle)
      send(pack({ op: 'write', address, value, id, window }, { ignoreUndefined: true }))
    })
  const stop = (id: number) => {
    if (open.delete(id)) send(pack({ op: 'unsubscribe', id }))
  }

  // Whether a check of the connection runs.
  let checking = false
  const check = async () => {
    if (checking || socket.readyState !== WebSocket.OPEN) return
    checking = true
    const first = socket
    const asked = performance.now()
    const silent = () => socket === first && heard < asked
    send(pack({ op: 'ping', id: ++count }))
    await wait(ANSWER)
    if (silent()) {
      tell(false)
      const second = new WebSocket(url)
      const opened = await Promise.race([new Promise(resolve => (second.onopen = () => resolve(true))), wait(ANSWER)])
      if (opened) await wait(LATE)
      if (opened && silent() && second.readyState === WebSocket.OPEN) {
        first.onmessage = first.onclose = null
        first.close()
        use(second)
      } else second.close()
    }
    checking = false
  }
  const visible = () => typeof document === 'undefined' || document.visibilityState === 'visible'
  setInterval(() => visible() && performance.now() - heard > QUIET && check(), 1000)
  if (typeof document !== 'undefined') {
    // The user came back to the web client, or the device to a network.
    document.addEventListener('visibilitychange', () => visible() && check())
    window.addEventListener('online', check)
  }

  return {
    subscribe(address, f, refused) {
      // The answer that waits for a call of `f`; answers that arrive during a call replace each other.
      let waiting: any
      let running = false
      const id = start({ op: 'subscribe', address }, async answer => {
        if (answer.op === 'error') {
          console.error(answer.message)
          return refused?.(answer.message)
        }
        waiting = answer
        if (running) return
        running = true
        // A subscriber that stopped is never called again, even with a revision waiting.
        while (waiting !== undefined && open.has(id)) {
          const newest = waiting
          waiting = undefined
          try {
            await f(newest.revision)
          } catch (error) {
            console.error(error)
          }
        }
        running = false
      })
      return () => stop(id)
    },
    open(view, receive, begin) {
      const address = `views/${view}/messages`
      const window: Window = { send: (type, fields = {}) => write(address, { type, fields }, id), close: () => stop(id) }
      let last: Promise<unknown> = Promise.resolve()
      const id = start({ op: 'subscribe', address }, answer => {
        if (answer.op === 'error') return console.error(answer.message)
        // A message that arrives after the end of the window is for nobody.
        last = last.then(() => open.has(id) && receive(decode(answer) as unknown as Message)).catch(console.error)
      }, () => begin?.(window))
      if (socket.readyState === WebSocket.OPEN) begin?.(window)
      return window
    },
    read: async (address, part = {}) => decode(await ask({ op: 'read', address, part })),
    write: (address, value) => write(address, value),
    request: async (address, name, args = {}) => (await ask({ op: 'request', address, name, arguments: args })).result,
  }
}

/**
 * One runtime interface over two: `terminals` takes the addresses that start with `terminal/`, and
 * `host` every other address. The desktop app DataBrowserLive holds the terminals, so they keep working
 * while the Julia host is busy, and the host holds the workspace.
 */
export function route(host: Runtime, terminals: Runtime): Runtime {
  const of = (address: string) => (address.startsWith('terminal/') ? terminals : host)
  return {
    subscribe: (address, f, refused) => of(address).subscribe(address, f, refused),
    open: (view, receive, begin) => host.open(view, receive, begin),
    read: (address, part) => of(address).read(address, part),
    write: (address, value) => of(address).write(address, value),
    request: (address, name, args) => of(address).request(address, name, args),
  }
}
