// Pictures of the views, for an agent that wants to see what it made. The host opens a hidden window of the desktop app
// with this page, and asks it for one view at a time, at the address `pictures`:
//
//     host ── pictures: {"view": "wave", "width": 800, "height": 600} ──▶ hidden page: loads the mods, draws the view
//     host ◀── picture.ready, with the errors ─────────────────────────── hidden page: has nothing left to draw
//     host ── window.picture ──▶ desktop app: a PNG file of the page
//
// For each picture, the page subscribes again to everything that it follows, as after a lost connection. So the mods and
// the view are read again, and a picture shows everything that the agent wrote before it asked. The window stays, because
// opening the viewer of a plot takes longer than anything else.

import type { Workspace, Window } from './runtime'
import { frames, loadMods, sources } from './mods'

/** How long a view can take until its picture, in milliseconds. The first plot of a Julia process can take 10 seconds. */
const LONGEST = 30000

// The connection of the page to the host. It counts what the view still waits for: reads, writes and requests without
// an answer, the function calls of its subscriptions, and values that the host still computes.
class Counted implements Workspace {
  // `begun` counts all of them, also those that ended.
  private begun = 0
  private waiting = 0
  // The addresses whose last reply says that a later value is on its way, and the revision of the last reply of each address.
  private late = new Set<string>()
  private revisions = new Map<string, number>()
  private changed = () => {}
  private windows = 0
  // For each subscription, the function that makes it again.
  private subscriptions = new Set<() => void>()

  constructor(private ws: Workspace) {}

  private async wait<T>(work: Promise<T>): Promise<T> {
    this.begun++
    this.waiting++
    try {
      return await work
    } finally {
      this.waiting--
      this.changed()
    }
  }

  // Note whether a later value of `address` is on its way, as a read of `revision` or a message of a window says.
  private note(address: string, working: boolean, revision = 0) {
    if (revision < (this.revisions.get(address) ?? -1)) return
    this.revisions.set(address, revision)
    if (working) this.late.add(address)
    else this.late.delete(address)
  }

  subscribe: Workspace['subscribe'] = (address, f) => {
    let stop = () => {}
    let last: Promise<unknown> = Promise.resolve()
    const start = () => {
      stop()
      // The first revision arrives soon after the host has the subscription.
      let first = () => {}
      this.wait(new Promise<void>(resolve => (first = resolve)))
      let ended = () => {}
      const end = new Promise<void>(resolve => (ended = resolve))
      const call: typeof f = revision => {
        // A call from before `again` ends first, so that what it read does not replace a newer value.
        const called = this.wait(Promise.race([last.then(() => f(revision)), end]))
        last = called.catch(() => {})
        first()
        return called
      }
      const unsubscribe = this.ws.subscribe(address, call, first)
      stop = () => {
        unsubscribe()
        first()
        // A window that draws its view again leaves the reads of the old drawing without an answer.
        ended()
        this.late.delete(address)
        this.revisions.delete(address)
        this.changed()
      }
    }
    start()
    this.subscriptions.add(start)
    return () => {
      this.subscriptions.delete(start)
      stop()
    }
  }
  read: Workspace['read'] = (address, part) =>
    this.wait(this.ws.read(address, part).then(reply => (this.note(address, reply.working, reply.revision), reply)))
  write: Workspace['write'] = (address, value) => this.wait(this.ws.write(address, value))
  open: Workspace['open'] = (view, receive, begin) => {
    const name = `window ${++this.windows}`
    const counted = (window: Window): Window => ({ ...window, send: (type, fields) => this.wait(window.send(type, fields)) })
    let window: Window
    const start = () => {
      window?.close()
      window = counted(this.ws.open(view, message => {
        // The message `Status` of a plot says whether a later one is on its way.
        if ('working' in message.fields) this.note(name, message.fields.working)
        return this.wait(Promise.resolve(receive(message)))
      }, window => begin?.(counted(window))))
    }
    start()
    this.subscriptions.add(start)
    return {
      send: (type, fields) => window.send(type, fields),
      close: () => {
        this.subscriptions.delete(start)
        window.close()
        this.late.delete(name)
        this.changed()
      },
    }
  }
  request: Workspace['request'] = (address, name, args) => this.wait(this.ws.request(address, name, args))

  // Subscribe again to everything, so that every value is read again.
  again() {
    for (const start of [...this.subscriptions]) start()
  }

  // Resolves once nothing waits and the pages in the frames have handled every answer. With `shown`, all of it is also on
  // the screen.
  async quiet(shown: boolean) {
    for (let begun = -1; begun !== this.begun || this.waiting || this.late.size; ) {
      // The code that waited for the last answer runs before this timer, and can ask for more.
      await new Promise(resolve => setTimeout(resolve))
      if (this.waiting || this.late.size) await new Promise<void>(resolve => (this.changed = resolve))
      else {
        begun = this.begun
        await Promise.all([...document.querySelectorAll('iframe')].map(frame => frames.get(frame)?.()))
        // The viewer of a plot draws its last messages within three frames, and everything else is on the page after one.
        for (let frames = !shown ? 0 : document.querySelector('canvas') ? 3 : 1; frames; frames--) await new Promise(requestAnimationFrame)
        // The observers of sizes run after the callbacks of a frame, and a plot opens in one.
        await new Promise(resolve => setTimeout(resolve))
      }
    }
  }
}

// The errors since the last picture: what the page writes to the console as an error, which includes each failure of a
// mod or a renderer, and the errors that nothing caught.
const errors = new Set<string>()
function textOf(error: any): string {
  // The stack of Chromium starts with the message, and the one of WebKit has the places only.
  const { stack, message } = error ?? {}
  let text = !stack ? String(error) : stack.includes(message) ? stack : `${error}\n${stack}`
  for (const [url, path] of sources) text = text.replaceAll(url, path)
  return text.trim()
}

/** Draw each view that the host asks for, with `show`. */
export function givePictures(host: Workspace, show: (ws: Workspace, asked: { view: string; width: number; height: number }) => Promise<void>) {
  const log = console.error
  console.error = (...values) => (log(...values), errors.add(values.map(textOf).join(' ')))
  window.addEventListener('error', event => {
    // The browser reports this when a new size changes another one, as that of a plot does, and then goes on.
    if (!event.message.startsWith('ResizeObserver loop')) errors.add(textOf(event.error ?? event.message))
  })
  window.addEventListener('unhandledrejection', event => errors.add(textOf(event.reason)))

  const ws = new Counted(host)
  let readAgain = () => {
    loadMods(ws)
    readAgain = () => ws.again()
  }
  host.subscribe('pictures', async () => {
    const reply = await host.read('pictures')
    if (reply.kind !== 'text' || !reply.text) return
    errors.clear()
    sources.clear()
    const drawn = async () => {
      readAgain()
      // A mod is there before the view draws, so that it draws once.
      await ws.quiet(false)
      await show(ws, JSON.parse(reply.text))
      await ws.quiet(true)
      return true
    }
    const late = new Promise<boolean>(resolve => setTimeout(() => resolve(false), LONGEST))
    const complete = await Promise.race([drawn(), late])
    await host.request('pictures', 'picture.ready', { revision: reply.revision, complete, errors: [...errors] })
  })
}
