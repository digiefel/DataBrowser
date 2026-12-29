// The mods of the project: renderers that the project keeps in its folder `mods`, next to its
// `databrowser.toml`. DataBrowserLive loads each one while it runs, and loads it again each time the
// file is saved:
//
//     mods/note.js   saved ──▶ host: files/mods/ and files/mods/note.js ──▶ import ──▶ windows of Note draw again
//     mods/note.html saved ──▶ host: files/mods/ and files/mods/note.html ──▶ a page in a frame of each window of Note
//     mods/typst/x.js saved ──▶ host: files/mods/typst/ and files/mods/typst/x.js ──▶ mods/typst/index.html in a frame again
//
// A mod that is a folder is an HTML mod, the page `index.html` in it. The page loads the other files
// of the folder by their paths, such as `<script src="x.js">`, from the address `/mods/typst/` at
// which the window serves the folder.
// A mod is for one view type of the host, by its name, and replaces the renderer that
// DataBrowserLive has for the kind of that type. A mod that gives the starting value of each state of
// its views, as `state` of a JavaScript mod or `<meta name="databrowser-state">` of an HTML mod,
// describes a view type of its own to the host, with the request `viewtype.describe`, each time it
// loads. For a type that the host has, the states add to those of the type. A mod for a type that the host does not have
// yet waits for it: the host lists its view types again when Revise loads a new one.
//
// A JavaScript mod exports one object, `{ view, render }`, where `render(el, view, ws)` draws as a
// renderer does, or a list of such objects. A Julia package gives its JavaScript as such a mod too, at the address `mods`. A mod of the project
// takes the place of one of a package. An HTML mod is a whole page, which names its view type in
// `<meta name="databrowser-view" content="Note">`. It runs in a frame, and reaches the workspace
// through the object `databrowser`, which the bridge below gives it: `databrowser.view`, with the same `state`,
// `write` and `follow` as the `view` of a renderer, and
// `read`, `write`, `subscribe`, `open` and `request` as `ws` has them, over messages between the frame and
// DataBrowserLive.

import { Table, Vector } from 'apache-arrow'
import { renderers, type Entries, type Renderer, type View } from './renderer'
import type { Reply, Workspace, Window } from './runtime'

/** The event that DataBrowserLive fires on `window` when the renderer of a kind changes, with the kind as its detail. */
export const RENDERER_CHANGED = 'db-renderer-changed'

// The renderers that come with DataBrowserLive, which a mod replaces while it exists.
const builtin = new Map<string, Renderer>()

// Use `draw` for `kind`, or the renderer that comes with DataBrowserLive when `draw` is undefined,
// and draw the windows of that kind again.
function use(kind: string, draw: Renderer | undefined) {
  if (!builtin.has(kind) && renderers.has(kind)) builtin.set(kind, renderers.get(kind)!)
  const next = draw ?? builtin.get(kind)
  if (next) renderers.set(kind, next)
  else renderers.delete(kind)
  window.dispatchEvent(new CustomEvent(RENDERER_CHANGED, { detail: kind }))
}

// What a mod gives: the name of its view type, its renderer, and, for a mod that describes its view
// type itself, the starting value of each state of its views, by name.
type Loaded = { type: string; draw: Renderer; state?: Record<string, unknown> }

/** The path of each JavaScript mod, by the address that it was imported from, which its errors name. */
export const sources = new Map<string, string>()

// Keep every state of `view` in `view.state`, so that a mod can use one in a handler, such as of a click, without following it.
const followAll = (view: View) => view.follow(Object.keys(view.addresses), () => {})

// The renderers that the JavaScript mod at `path` gives, each with the name of its view type.
async function moduleMod(source: string, path: string): Promise<Loaded[]> {
  const url = URL.createObjectURL(new Blob([source], { type: 'text/javascript' }))
  sources.set(url, path)
  try {
    const { default: mod } = await import(/* @vite-ignore */ url)
    return [mod].flat().map(mod => {
      if (typeof mod?.view !== 'string' || typeof mod?.render !== 'function') throw new Error('a mod exports { view, render }, or a list of these')
      if (mod.state !== undefined && (typeof mod.state !== 'object' || mod.state === null)) throw new Error('the state of a mod is an object')
      return { type: mod.view, state: mod.state, draw: (el, view, ws) => (followAll(view), mod.render(el, view, ws)) }
    })
  } finally {
    URL.revokeObjectURL(url)
  }
}

// The renderer that an HTML mod gives, and the name of its view type. The page of a mod that is a
// folder finds its other files at `base`, the address at which the window serves that folder.
function pageMod(source: string, base?: string): Loaded[] {
  const head = new DOMParser().parseFromString(source, 'text/html')
  const type = head.querySelector('meta[name="databrowser-view"]')?.getAttribute('content')
  if (!type) throw new Error('an HTML mod names its view type in <meta name="databrowser-view" content="...">')
  const described = head.querySelector('meta[name="databrowser-state"]')?.getAttribute('content')
  const state = described ? JSON.parse(described) : undefined
  const page = base ? `<base href="${base}">` + source : source
  return [{ type, state, draw: (el, view, ws) => frame(el, ws, view, page) }]
}

// Follow each file in the folder at `folder`, such as `files/mods/typst/`, and in its folders, and call
// `changed` once after the files change. Return the function that stops following them.
function followFolder(ws: Workspace, folder: string, changed: () => unknown): () => void {
  const stops = new Map<string, () => void>()
  const stop = ws.subscribe(folder, async () => {
    const names = ((await ws.read(folder).catch(() => undefined)) as (Reply & { kind: 'array' }) | undefined)?.values ?? []
    const present = new Set(Array.from(names, name => folder + String(name)))
    for (const [address, stop] of stops) if (!present.has(address)) stop(), stops.delete(address)
    for (const address of present) {
      if (!stops.has(address)) stops.set(address, address.endsWith('/') ? followFolder(ws, address, changed) : ws.subscribe(address, changed))
    }
    await changed()
  })
  return () => {
    stop()
    for (const stop of stops.values()) stop()
  }
}

// Call `f` once, 50 ms after the last of several calls of the function that this returns, so that
// a folder whose files change together loads once. Each of these calls gives a promise that resolves after `f`.
function settled(f: () => Promise<void>): () => Promise<void> {
  let timer: ReturnType<typeof setTimeout> | undefined
  let waiting: (() => void)[] = []
  return () => {
    clearTimeout(timer)
    timer = setTimeout(async () => {
      const called = waiting.splice(0)
      await f()
      for (const done of called) done()
    }, 50)
    return new Promise(resolve => waiting.push(resolve))
  }
}

/** For each frame of an HTML mod, a function whose promise resolves once its page has loaded and has handled every message. */
export const frames = new WeakMap<Element, () => Promise<unknown>>()

/**
 * Show the page `source` in a frame in `el`, and answer the messages of its bridge with `ws`. The
 * frame has a origin of its own, so the page reaches DataBrowserLive only through these messages.
 */
function frame(el: HTMLElement, ws: Workspace, view: View, source: string) {
  const frame = document.createElement('iframe')
  frame.className = 'mod'
  frame.sandbox.add('allow-scripts')
  frame.srcdoc = `<script>${BRIDGE}</script><script>Object.assign(databrowser.view, ${JSON.stringify({ ...view, state: undefined })}); databrowser.view.follow(Object.keys(databrowser.view.addresses), () => {})</script>` + source
  // The subscriptions of the page, by the number that the bridge gives them.
  const stops = new Map<number, () => void>()
  const windows = new Map<number, Window>()
  // For each output that the page follows, the function that asks for another part of it.
  const parts = new Map<number, (part: Entries) => void>()
  // The functions that tell the page the states that it follows, and the number of its writes of states so far. The page
  // ignores the states that DataBrowserLive sent before it had the last of these writes.
  const follows: (() => void)[] = []
  let written = 0
  const loaded = new Promise(resolve => (frame.onload = resolve))
  let handled = () => {}
  const answer = (id: number, message: Record<string, unknown>) => frame.contentWindow?.postMessage({ id, ...message }, '*')
  const listen = async ({ source, data }: MessageEvent) => {
    if (source !== frame.contentWindow || typeof data?.op !== 'string') return
    const { id, op, address } = data
    try {
      if (op === 'read') answer(id, { reply: plain(await ws.read(address, data.part)) })
      else if (op === 'write') ws.write(address, data.value)
      else if (op === 'follow' && typeof data.names === 'string') parts.set(id, view.follow(data.names, value => answer(id, { value: plain(value) }), data.part))
      else if (op === 'part') parts.get(id)?.(data.part)
      else if (op === 'follow') {
        const tell = () => answer(id, { written, state: Object.fromEntries(data.names.filter((name: string) => name in view.state).map((name: string) => [name, view.state[name]])) })
        follows.push(tell)
        view.follow(data.names, tell)
      } else if (op === 'state') {
        written++
        view.write(data.values, data.options)
        for (const tell of follows) tell()
      } else if (op === 'request') answer(id, { result: plain(await ws.request(address, data.name, data.args)) })
      else if (op === 'subscribe') stops.set(id, ws.subscribe(address, revision => answer(id, { revision })))
      else if (op === 'open') {
        windows.set(id, ws.open(data.view, message => answer(id, { message: plain(message) }), () => answer(id, { begin: true })))
        stops.set(id, () => (windows.get(id)?.close(), windows.delete(id)))
      } else if (op === 'send') windows.get(id)?.send(data.type, data.fields)
      else if (op === 'unsubscribe') stops.get(id)?.(), stops.delete(id)
      else if (op === 'handled') handled()
      else if (op === 'error') console.error(data.message)
    } catch (error) {
      answer(id, { error: String((error as Error).message ?? error) })
    }
  }
  const stop = () => {
    window.removeEventListener('message', listen)
    for (const stop of stops.values()) stop()
    stops.clear()
  }
  window.addEventListener('message', listen)
  // Messages arrive in order, so the answer to the message 0 comes after the page handled those before it.
  frames.set(frame, () => loaded.then(() => new Promise<void>(resolve => {
    handled = resolve
    answer(0, {})
  })))
  el.replaceChildren(frame)
  // The window calls it when it draws the view again or closes.
  return stop
}

/** A value that can pass to the frame: each table of Arrow becomes a list of rows, each row an object, and a list in a cell an array. */
function plain(value: unknown): unknown {
  if (value === null || typeof value !== 'object' || ArrayBuffer.isView(value)) return value
  if (value instanceof Table) return value.toArray().map(row => plain(row.toJSON()))
  if (value instanceof Vector) return [...value].map(plain)
  if (Array.isArray(value)) return value.map(plain)
  return Object.fromEntries(Object.entries(value).map(([name, field]) => [name, plain(field)]))
}

// The script that runs first in the frame of an HTML mod: the object `databrowser`, whose functions
// pass each call to DataBrowserLive as a message, and give the answer that comes back.
const BRIDGE = `
window.databrowser = (() => {
  let count = 0
  const waiting = new Map([[0, () => send({ op: 'handled' })]])
  addEventListener('message', ({ source, data }) => {
    if (source !== parent || !waiting.has(data?.id)) return
    waiting.get(data.id)(data)
  })
  const send = message => parent.postMessage(message, '*')
  // The errors of the page. A script or an image that fails to load has no message.
  addEventListener('error', event => {
    const failed = event.target?.src ?? event.target?.href
    send({ op: 'error', message: failed ? 'Failed to load ' + failed : String(event.error?.stack ?? event.message) })
  }, true)
  addEventListener('unhandledrejection', ({ reason }) => send({ op: 'error', message: String(reason?.stack ?? reason) }))
  const ask = message => new Promise((resolve, reject) => {
    const id = ++count
    waiting.set(id, answer => {
      waiting.delete(id)
      answer.error === undefined ? resolve(answer.reply ?? answer.result) : reject(new Error(answer.error))
    })
    send({ ...message, id })
  })
  // The states of the view, as src/state.ts gives them to a renderer.
  const state = {}, followers = []
  let written = 0
  const view = {
    state,
    write(values, options) {
      written++
      Object.assign(state, values)
      send({ op: 'state', values, options })
      for (const tell of followers) tell()
    },
    follow(asked, f, part) {
      const id = ++count
      if (typeof asked === 'string' && asked.split('/')[0] === 'output') {
        waiting.set(id, answer => (answer.error === undefined ? f(answer.value) : Promise.reject(new Error(answer.error))))
        send({ op: 'follow', names: asked, part, id })
        return part => send({ op: 'part', part, id })
      }
      const names = [asked].flat()
      let shown
      const tell = () => {
        const now = names.every(name => name in state) ? JSON.stringify(names.map(name => state[name])) : undefined
        if (now === shown) return
        shown = now
        f()
      }
      followers.push(tell)
      waiting.set(id, answer => {
        if (answer.written !== written) return
        Object.assign(state, answer.state)
        tell()
      })
      send({ op: 'follow', names, id })
      return () => {}
    },
  }
  return {
    view,
    read: (address, part = {}) => ask({ op: 'read', address, part }),
    write: (address, value) => send({ op: 'write', address, value }),
    request: (address, name, args = {}) => ask({ op: 'request', address, name, args }),
    open(view, receive, begin) {
      const id = ++count
      const window = {
        send: (type, fields = {}) => send({ op: 'send', type, fields, id }),
        close() { waiting.delete(id); send({ op: 'unsubscribe', id }) },
      }
      waiting.set(id, ({ message }) => message ? receive(message) : begin?.(window))
      send({ op: 'open', view, id })
      return window
    },
    subscribe(address, f) {
      const id = ++count
      waiting.set(id, ({ revision }) => f(revision))
      send({ op: 'subscribe', address, id })
      return () => { waiting.delete(id); send({ op: 'unsubscribe', id }) }
    },
  }
})()
`.replace(/<\/script/gi, '<\\/script')

// `loaded`, after the host has each view type in it that gives the states of its views. `file` is
// the path of the mod, whose code a code view shows.
async function described(ws: Workspace, loaded: Loaded[], file: string): Promise<Loaded[]> {
  for (const { type, state } of loaded) if (state) await ws.request('viewtypes', 'viewtype.describe', { type, state, file })
  return loaded
}

/**
 * Load the mods of the project, and follow the folder `mods`: a new or saved mod loads, and a mod
 * that goes away gives its kind back to the renderer that comes with DataBrowserLive.
 */
export function loadMods(ws: Workspace) {
  // The kind of each view type of the host, by the name of the type.
  let kinds = new Map<string, string>()
  // Each mod, by its file name: what stops following its file, and what it gives.
  const mods = new Map<string, { stop: () => void; loaded?: Loaded[] }>()
  // What the mods of the Julia packages give.
  let packages: Loaded[] = []
  // The kinds that a mod draws now.
  let applied = new Set<string>()

  // Give each kind the renderer of its mod, and each kind that lost its mod its own renderer again.
  // A mod loaded again is a new renderer, so its windows draw again.
  const apply = () => {
    const wanted = new Map<string, Renderer>()
    // A view that only stands in code is not in the list of the host. Its type is its kind.
    for (const { type, draw } of [...packages, ...[...mods.values()].flatMap(mod => mod.loaded ?? [])]) wanted.set(kinds.get(type) ?? type, draw)
    for (const kind of new Set([...applied, ...wanted.keys()])) {
      if (renderers.get(kind) !== (wanted.get(kind) ?? builtin.get(kind))) use(kind, wanted.get(kind))
    }
    applied = new Set(wanted.keys())
  }

  ws.subscribe('viewtypes', async () => {
    const reply = await ws.read('viewtypes').catch(() => undefined)
    if (reply?.kind !== 'table') return
    // A mod names a type by its name alone, such as `Note` for `Main.Note`, or with its module.
    kinds = new Map()
    for (const { type, kind } of reply.table.toArray()) {
      kinds.set(String(type), String(kind))
      kinds.set(String(type).split('.').at(-1)!, String(kind))
    }
    apply()
  })
  ws.subscribe('mods', async () => {
    const reply = await ws.read('mods').catch(() => undefined)
    if (reply?.kind !== 'table') return
    const loaded = await Promise.all(reply.table.toArray().map(({ name, source }) => moduleMod(String(source), `the package ${name}`).catch(error => {
      console.error(`The mod of the package ${name} failed to load:`, error)
      return []
    })))
    packages = loaded.flat()
    apply()
  })
  ws.subscribe('files/mods/', async () => {
    const names = ((await ws.read('files/mods/').catch(() => undefined)) as (Reply & { kind: 'array' }) | undefined)?.values ?? []
    const present = new Set(Array.from(names, String).filter(name => /\.js$|\.html$|\/$/.test(name)))
    for (const [name, mod] of mods) if (!present.has(name)) mod.stop(), mods.delete(name)
    for (const name of present) {
      if (mods.has(name)) continue
      const mod: { stop: () => void; loaded?: Loaded[] } = { stop: () => {} }
      mods.set(name, mod)
      // A mod that is a folder is the page `index.html` in it, which loads the other files of the
      // folder by their paths. It loads again when any file in the folder changes.
      if (name.endsWith('/')) {
        const load = async () => {
          const reply = await ws.read(`files/mods/${name}index.html`).catch(() => undefined)
          if (reply?.kind !== 'text' || !reply.text) return console.error(`The mod mods/${name} has no index.html`)
          try {
            mod.loaded = await described(ws, pageMod(reply.text, new URL(`mods/${name}`, document.baseURI).href), `mods/${name}index.html`)
          } catch (error) {
            return console.error(`The mod mods/${name} failed to load:`, error)
          }
          apply()
        }
        mod.stop = followFolder(ws, `files/mods/${name}`, settled(load))
        continue
      }
      mod.stop = ws.subscribe(`files/mods/${name}`, async () => {
        const reply = await ws.read(`files/mods/${name}`)
        if (reply.kind !== 'text' || !reply.text) return
        try {
          mod.loaded = await described(ws, name.endsWith('.js') ? await moduleMod(reply.text, `mods/${name}`) : pageMod(reply.text), `mods/${name}`)
        } catch (error) {
          console.error(`The mod mods/${name} failed to load:`, error)
          return
        }
        apply()
      })
    }
    apply()
  })
}
