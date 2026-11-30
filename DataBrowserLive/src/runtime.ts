// The runtime client: the runtime interface as renderers use it. Under it are five commands of the
// Rust side of the client (`src-tauri/src/main.rs`), which sends each address to the host that
// owns it and connects again to a host that restarts:
//
//     renderers ── rt.subscribe, rt.read, ──▶ invoke('subscribe' | 'unsubscribe' | 'read' | 'write' | 'request')
//                  rt.write, rt.request
//
// The reply to a read or to a request arrives as the bytes of the MessagePack map that the host sent.

import { Channel, invoke } from '@tauri-apps/api/core'
import { decode as unpack } from '@msgpack/msgpack'
import { tableFromIPC, type Table } from 'apache-arrow'

/** A range `[first, last)`, counted from 0, with an optional step. */
export type Span = [number, number] | [number, number, number]

/**
 * The part of a value to read, in the terms of its kind; a part left out is the whole. `path`
 * leads from the value at the address to the value to read, such as `[id, 'data']` for the data
 * of an item of an input. `mime` asks for a representation of the value in place of a part.
 */
export type Part = {
  path?: string[]
  /** For a table or a list of items: the rows, and the names of the columns. */
  rows?: Span
  columns?: string[]
  /** For an array: a range for each dimension, where null is the whole dimension. */
  ranges?: (Span | null)[]
  /** For a text or bytes: a range of bytes. */
  range?: Span
  /** For a structure: a range of its fields. */
  fields?: Span
  mime?: string
  /** For the input of a tree view: the id of a group, whose members the read gives, one on each line. */
  group?: string
}

/** A field of a structure: its name, the kind and a summary of its value, and the value itself when it is a scalar or a short text. */
export type Field = { name: string; kind: string; summary: string; value: unknown }

/**
 * The reply to a read. `kind` says what kind of value the reply holds, and so which fields it has.
 * `working` tells that a later value is on its way, and a new revision then follows. A value
 * also has `type`, the name of its Julia type, and `representations`, the MIME types that it
 * can be shown as.
 */
export type Reply = { revision: number; working: boolean; type?: string; representations?: string[] } & (
  | { kind: 'table' | 'items' | 'views'; table: Table; total: number; columns?: string[] }
  /** The elements in `values`, the first dimension running fastest; `shape` is the size of the part, and `size` of the whole array. With `json`, each element is JSON text. */
  | { kind: 'array'; values: ArrayLike<unknown>; json: boolean; shape: number[]; size: number[]; ranges: number[][] }
  | { kind: 'text'; text: string; range: [number, number]; total: number }
  /** `start` is the first byte that an output of a terminal still keeps. */
  | { kind: 'bytes'; bytes: Uint8Array; range: [number, number]; total: number; start?: number }
  | { kind: 'scalar'; value: unknown }
  | { kind: 'failure'; message: string }
  | { kind: 'structure'; fields: Field[]; total: number }
  /** For each subitem of an item, its id, and for each dimension of the data, the positions that it holds, as sorted ranges. */
  | { kind: 'subitems'; subitems: { id: string; indices: Span[][] }[] }
  | { kind: 'representation'; mime: string; bytes: Uint8Array }
  /** A view as `databrowser.toml` keeps it, which the request `view.add` takes back. */
  | { kind: 'view'; view: Record<string, unknown> }
)

/** The reply to a read, from the fields of the message of the host, where a binary field holds bytes. */
export function decode(message: Record<string, any>): Reply {
  if (message.table) message.table = tableFromIPC(message.table)
  if (message.values) {
    const column = tableFromIPC(message.values).getChildAt(0)!
    message.json = tableFromIPC(message.values).schema.fields[0].metadata.has('json')
    message.values = column.toArray()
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
  if (reply.kind === 'array') return reply.json ? Array.from(reply.values, value => JSON.parse(String(value))) : Array.from(reply.values)
  if (reply.kind === 'structure') return Object.fromEntries(reply.fields.map(field => [field.name, field.value]))
  return undefined
}

/** What a renderer uses to reach the workspace. Addresses come from the view it draws. */
export interface Runtime {
  /**
   * Call `f` when `address` has a new revision. `f` gets the newest revision only, and is not
   * called again until its previous call returned. The function returned stops the calls.
   */
  subscribe(address: string, f: (revision: number) => unknown): () => void
  /** Ask for a part of the value at `address`. */
  read(address: string, part?: Part): Promise<Reply>
  /** Make a new revision of `address` with `value`. Nothing waits for the host. */
  write(address: string, value: unknown): void
  /** Ask the host that owns `address` to do what `name` names, such as `terminal.start`, and give its result. */
  request(address: string, name: string, args?: Record<string, unknown>): Promise<any>
}

/** The runtime interface of the workspace that the Rust side of the client reaches. */
export function connect(): Runtime {
  return {
    subscribe(address, f) {
      // The revision that waits for a call of `f`; revisions that arrive during a call replace each other.
      let waiting: number | undefined
      let running = false
      let stopped = false
      const onRevision = new Channel<number>(async revision => {
        waiting = revision
        if (running) return
        running = true
        while (waiting !== undefined && !stopped) {
          const newest = waiting
          waiting = undefined
          try {
            await f(newest)
          } catch (error) {
            console.error(error)
          }
        }
        running = false
      })
      const id = invoke<number>('subscribe', { address, onRevision })
      return () => {
        // A subscriber that stopped is never called again, even with a revision waiting.
        stopped = true
        id.then(id => invoke('unsubscribe', { id }))
      }
    },
    async read(address, part = {}) {
      // A read that fails rejects with the message of the host.
      const bytes = await invoke<ArrayBuffer>('read', { address, part }).catch(message => Promise.reject(new Error(message)))
      return decode(unpack(new Uint8Array(bytes)) as Record<string, any>)
    },
    // TODO: a write made while the host is away is lost.
    // TODO: keep the capabilities of the `hello` reply, so that a view can disable what the host lacks.
    write(address, value) {
      invoke('write', { address, value })
    },
    async request(address, name, args = {}) {
      // A request that fails rejects with the message of the host.
      const bytes = await invoke<ArrayBuffer>('request', { address, name, arguments: args }).catch(message => Promise.reject(new Error(message)))
      return (unpack(new Uint8Array(bytes)) as { result: unknown }).result
    },
  }
}
