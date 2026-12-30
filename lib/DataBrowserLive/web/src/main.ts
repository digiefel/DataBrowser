// The shell: a tiling window system. Windows divide the screen and each shows one view of the
// workspace, a terminal or a REPL. A view lives as long as a window shows it: a split makes a copy
// of the view, and closing its last window removes it, which undo brings back. The layout, a tree
// of splits, is a setting of this client, which the workspace keeps.
// TODO: detach a window into an OS window, and show a layout inside a window.
// TODO: the zoomed window and the focused window are kept by each client and lost at a restart.

import './style.css'
import { MENU, phone } from './phone'
import './metadata'
import './tree'
import './plot'
import './code'
import './structure'
import './text'
import './page'
import './image'
import './grid'
import './data'
import './terminal'
import { at, connect, route, whole, type Workspace } from './runtime'
import { drawingStates, renderers, type DeclaredView } from './renderer'
import { withState } from './state'
import { loadMods, RENDERER_CHANGED } from './mods'
import { givePictures } from './pictures'
import { commands, followProject, keyOf, notice, run } from './commands'
import { several } from './list'
import { pick, type Choice } from './picker'
import { toggleSettings } from './settings'
import { toggleStatus } from './status'
import { followPairing } from './pair'
import { ancestors, insert, isSplit, leaves, neighbor, place, remove, screens, type Direction, type Layout, type Leaf, type Rect, type Split } from './layout'

// Whether two JSON values are equal, whatever the order of their keys.
const same = (a: any, b: any): boolean =>
  a === b ||
  (!!a && !!b && typeof a === 'object' && typeof b === 'object' &&
    Object.keys(a).length === Object.keys(b).length && Object.keys(a).every(key => same(a[key], b[key])))

// Whether a window shows a terminal or a REPL, such as `terminal/3f2a`, rather than a view of the workspace.
const terminal = (view: string) => /^(terminal|repl)\//.test(view)
// A new id of a window, a terminal or a REPL.
const fresh = () => crypto.randomUUID().slice(0, 8)

/** A change of the windows, as undo and redo take it: the layout before and after it, and the focused window in each. */
type Step = { before: Layout | undefined; after: Layout | undefined; focused: [string, string] }

// The window of the desktop app DataBrowserLive gives its page two addresses: the Julia host's, for
// the workspace, and the desktop app's own, for the terminals. It also gives the folder of the
// workspace, where terminals start, and the folder where terminals keep their output. In the hidden window
// that an agent gets its pictures from, `databrowserPictures` is true (`pictures.ts`). In a browser, such
// as that of a phone, the web client has none of these: the Julia host itself gave it, at `<address>/web/`,
// so it knows the address of the host, and it has no terminals.
declare global {
  interface Window {
    databrowser?: string
    databrowserTerminals?: string
    databrowserFolder?: string
    databrowserTerminalOutputs?: string
    databrowserPictures?: boolean
  }
}
// While the Julia host does not answer, `style.css` says so in the status bar and fades the windows.
const host = connect(
  window.databrowser ?? new URL('..', location.href).href.replace(/^http/, 'ws').replace(/\/$/, ''),
  now => document.body.classList.toggle('no-answer', !now),
)
const ws = window.databrowserTerminals ? route(host, connect(window.databrowserTerminals)) : host
// A window whose kind has a new renderer, such as a mod saved again, draws its view again.
window.addEventListener(RENDERER_CHANGED, event => {
  const kind = (event as CustomEvent<string>).detail
  for (const window of document.querySelectorAll<DBWindow>('db-window')) if (window.view?.kind === kind) window.redraw()
})

// The drawing of each button: 12 by 12, in the color of the text.
const icon = (path: string) => `<svg viewBox="0 0 12 12" width="12" height="12" fill="none" stroke="currentColor">${path}</svg>`
// The button of a window whose view takes items: drag it to another window to follow that window's selection.
const plug = icon('<circle cx="3" cy="6" r="1.5"/><path d="M4.5 6h3M7.5 3.5v5M7.5 4.5h3M7.5 7.5h3"/>')
// The buttons of a view that runs code of the project: one runs it, or ends the run, and one says whether it runs at each change.
const RUN = icon('<path fill="currentColor" d="M3.5 2.5v7l6-3.5z"/>')
const STOP = icon('<rect fill="currentColor" x="3" y="3" width="6" height="6" rx="1"/>')
const REPEAT = icon('<path d="M2 6V5a2 2 0 0 1 2-2h5M7.5 1.2 9.3 3 7.5 4.8M10 6v1a2 2 0 0 1-2 2H3M4.5 7.2 2.7 9l1.8 1.8"/>')
// The button that pairs a device: a phone.
const DEVICE = icon('<rect x="3" y="1" width="6" height="10" rx="1.2"/><path d="M5.3 9.2h1.4"/>')
const buttons = Object.entries<string>(phone ? {
  'select.several': icon('<circle cx="6" cy="6" r="4.5"/><path d="M4 6.2 5.4 7.6 8 4.6"/>'),
  'window.menu': icon('<path stroke-width="1.6" stroke-linecap="round" d="M2.5 6h0M6 6h0M9.5 6h0"/>'),
} : {
  'window.split-right': icon('<rect x="1.5" y="2.5" width="9" height="7" rx="1"/><path d="M6 2.5v7"/>'),
  'window.split-down': icon('<rect x="1.5" y="2.5" width="9" height="7" rx="1"/><path d="M1.5 6h9"/>'),
  'window.zoom': icon('<path d="M7 1.5h3.5V5M5 10.5H1.5V7M10.5 1.5 7 5M1.5 10.5 5 7"/>'),
  'window.close': icon('<path d="M3 3l6 6M9 3l-6 6"/>'),
})

// The address of the input that the wire of the view `view` changes. A new code view follows nothing
// yet, so the list of the views leaves out its input.
const inputOf = (view: DeclaredView): string | undefined => (view.kind === 'code' ? `views/${view.id}/input/code` : Object.values(view.inputs)[0])

/** A window: one view on screen, under a thin title bar with the view's label and kind. */
class DBWindow extends HTMLElement {
  stops: (() => void)[] = []
  ws = ws
  // What the renderer returned: a promise, if it draws later.
  drawing: unknown
  declared = ''
  id = ''
  view: DeclaredView | undefined
  // Of a view that runs code: whether the code runs at each change, and whether the view is up to date.
  run: { mode: string; state: string } | undefined
  // The title that the program of a terminal sets.
  programTitle = ''

  // Show `label` in the title bar. The view stays as it is drawn.
  name(label: string) {
    const name = this.querySelector('header .view')
    if (name && name.textContent !== label) name.textContent = label
  }

  // Edit the label in the title bar. Enter or leaving the field gives a changed label to `done`; Escape keeps the old one.
  rename(done: (label: string) => void) {
    const name = this.querySelector<HTMLElement>('header .view')
    if (!name) return
    const input = document.createElement('input')
    input.className = 'rename'
    input.value = name.textContent ?? ''
    input.spellcheck = false
    let finished = false
    const finish = (keep: boolean) => {
      if (finished) return
      finished = true
      input.replaceWith(name)
      if (keep && input.value.trim() !== name.textContent) done(input.value.trim())
      this.focus()
    }
    // The keys go to the field, and run no command.
    input.onkeydown = event => {
      event.stopPropagation()
      if (event.key === 'Enter') finish(true)
      if (event.key === 'Escape') finish(false)
    }
    input.onblur = () => finish(true)
    name.replaceWith(input)
    input.focus()
    input.select()
  }

  // Draw the view `id`. A window keeps what it shows until the declaration of its view changes.
  show(id: string, view: DeclaredView | undefined) {
    const declared = JSON.stringify(view ?? id)
    if (declared === this.declared) return
    this.declared = declared
    this.id = id
    this.view = view
    for (const stop of this.stops.splice(0)) stop()

    const title = document.createElement('header')
    const body = document.createElement('div')
    // A view with an input shows what the input follows, in the button that changes it.
    const wired = view && inputOf(view) ? `<button class="wire" title="Drag to a window to ${view.kind === 'code' ? 'show its code' : 'follow its selection'}; click for more">${plug}<span></span></button>` : ''
    title.innerHTML =
      `<button class="view" data-command="window.${phone ? 'menu' : 'open-view'}"></button>${wired}<span class="kind"></span>` +
      buttons.map(([name, drawing]) => `<button data-command="${name}">${drawing}</button>`).join('')
    if (view?.selects.of !== 'items') title.querySelector('[data-command="select.several"]')?.remove()
    title.querySelector('.kind')!.textContent = view?.kind ?? 'Missing'
    // The error that stopped the view.
    const notice = document.createElement('span')
    notice.className = 'notice'
    title.querySelector('.kind')!.after(notice)
    if (view?.runs) {
      const once = document.createElement('button')
      once.className = 'run'
      once.dataset.command = 'view.run'
      const repeat = document.createElement('button')
      repeat.dataset.command = 'view.continuous'
      repeat.innerHTML = REPEAT
      notice.after(once, repeat)
      const address = `views/${view.id}/run`
      this.stops.push(this.ws.subscribe(address, async () => {
        // The view can be gone before its answer comes, as when an undo removes it.
        const reply = await this.ws.read(address).catch(() => undefined)
        if (reply?.kind !== 'run') return
        this.run = reply
        repeat.ariaPressed = String(reply.mode === 'continuous')
        // A code view at each change still waits while its plot does.
        once.hidden = reply.mode === 'continuous' && reply.state === 'current'
        once.classList.toggle('behind', reply.state === 'behind')
        once.innerHTML = `${reply.state === 'running' ? STOP : RUN}<span>${reply.state === 'running' ? 'Stop' : 'Run'}</span>`
      }))
    }
    // The choices for the code of the view, such as a merge or a filter: the button shows the picked one, and is there when the view has several.
    if (view?.addresses.choice) {
      const choose = document.createElement('button')
      choose.className = 'choice'
      choose.title = 'Choose the code of the view'
      choose.hidden = true
      notice.before(choose)
      const address = `views/${view.id}/code`
      const read = async () => {
        const reply = await this.ws.read(address, { columns: ['label', 'state', 'picked'] }).catch(() => undefined)
        const choices: { label: string; state: string; picked: boolean }[] = reply?.kind === 'table' ? reply.table.toArray() : []
        // The plots of a `MakieView` have a menu of their own in the window.
        choose.hidden = choices.length < 2 || choices[0].state !== 'choice'
        choose.textContent = choices.find(({ picked }) => picked)?.label ?? ''
        choose.onclick = () => pick('Code', choices.map(({ label, picked }) => ({ label, hint: picked ? '✓' : '', value: label })), choice => this.ws.write(view.addresses.choice, choice))
      }
      this.stops.push(this.ws.subscribe(address, read), this.ws.subscribe(view.addresses.choice, read))
    }
    // The items that failed, which the output of the view leaves out.
    let leftOut = { text: '', title: '' }
    if (view && inputOf(view)) {
      const address = `views/${view.id}/output/failed`
      this.stops.push(this.ws.subscribe(address, async () => {
        // The view can be gone before its answer comes.
        const reply = await this.ws.read(address, { rows: [0, 20] }).catch(() => undefined)
        if (reply?.kind !== 'table') return
        leftOut = { text: reply.total ? `Left out ${reply.total} failed item${reply.total === 1 ? '' : 's'}` : '', title: [...reply.table].map(item => `${item.label}: ${item.error}`).join('\n') }
        tell()
      }))
    }
    // The last error by the address that the renderer followed, or '' for the renderer itself.
    const failures = new Map<string, string>()
    const failed = (address: string, message?: string) => {
      if (message === undefined) failures.delete(address)
      else failures.set(address, message)
      tell()
    }
    const tell = () => {
      const error = [...failures.values()][0]
      notice.textContent = error ?? leftOut.text
      notice.title = error ?? leftOut.title
    }
    this.tabIndex = 0
    this.replaceChildren(title, body)
    // A kind without a renderer shows its name.
    const draw = view && renderers.get(view.kind)
    if (!draw) {
      body.className = 'empty'
      body.textContent = view?.kind ?? ''
      return
    }
    // The renderer's subscriptions end when the window closes. A renderer that waited for the host can
    // still subscribe and read after that: the subscription does nothing, and the read gets no answer,
    // since the view may be gone.
    let drawn = true
    this.stops.push(() => (drawn = false))
    const subscribe: Workspace['subscribe'] = (address, f, refused = message => failed(address, message)) => {
      if (!drawn) return () => {}
      const follow: typeof f = async revision => {
        try {
          await f(revision)
          failed(address)
        } catch (error) {
          failed(address, String((error as Error)?.message ?? error))
          throw error
        }
      }
      const stop = this.ws.subscribe(address, follow, refused)
      this.stops.push(stop)
      return stop
    }
    const read: Workspace['read'] = (address, part) =>
      new Promise((resolve, reject) => this.ws.read(address, part).then(reply => drawn && resolve(reply), error => drawn && reject(error)))
    const open: Workspace['open'] = (...given) => {
      const window = this.ws.open(...given)
      this.stops.push(window.close)
      if (!drawn) window.close()
      return window
    }
    // A renderer that fails leaves the other windows alone.
    try {
      const reached = { subscribe, read, open, write: this.ws.write, request: this.ws.request }
      this.drawing = draw(body, withState(reached, view), reached)
      if (typeof this.drawing === 'function') this.stops.push(this.drawing as () => void)
    } catch (error) {
      console.error(error)
      failed('', String((error as Error)?.message ?? error))
    }
  }

  // Show where the view takes its items from: `source`, such as the label of the view whose selection it follows.
  source(source: string) {
    const text = this.querySelector('header .wire span')
    if (text && text.textContent !== source) text.textContent = source
  }

  // Draw the view again with the renderer of its kind, which changed.
  redraw() {
    this.declared = ''
    this.show(this.id, this.view)
  }

  // Stop drawing, and leave the screen.
  close() {
    for (const stop of this.stops) stop()
    this.remove()
  }
}

// The address of the layout in the workspace: a setting of the client DataBrowserLive. Another client
// keeps its own layout, and so does a phone, whose screen needs another arrangement.
const LAYOUT = `clients/DataBrowserLive${phone ? 'Phone' : ''}/layout`

// The views of the workspace, each with its label. The workspace learns the states that only a renderer uses here, before the first view of its kind is drawn. A new
// Julia process learns them again.
async function readViews(ws: Workspace, declared = false): Promise<{ view: DeclaredView; label: string }[]> {
  const views = await declaredViews(ws)
  const missing = [...drawingStates].filter(([kind, state]) => views.some(({ view }) => view.kind === kind && Object.keys(state).some(name => !(name in view.addresses))))
  if (declared || !missing.length) return views
  await Promise.all(missing.map(([kind, state]) => ws.request('viewtypes', 'viewtype.describe', { kind, state })))
  return readViews(ws, true)
}
async function declaredViews(ws: Workspace): Promise<{ view: DeclaredView; label: string }[]> {
  const reply = await ws.read('views')
  return (reply.kind === 'views' ? reply.table.toArray() : []).map(row => ({
    view: { id: row.id, kind: row.kind, output: `views/${row.id}/output`, inputs: JSON.parse(row.inputs), addresses: JSON.parse(row.state), follows: JSON.parse(row.follows), selects: JSON.parse(row.selects), runs: row.messages.includes('Start') && row.messages.includes('Stop') },
    label: row.label,
  }))
}

/** The tiling layout: it divides the screen among windows, as the tree of splits at the address `LAYOUT` says. */
class DBTiling extends HTMLElement {
  views = new Map<string, DeclaredView>()
  // The label of each view, by its id.
  labels = new Map<string, string>()
  // The ids of the views that had the keyboard focus, the latest first.
  recent: string[] = []
  // The layout on screen, which the workspace keeps; `undefined` when the screen has no window.
  layout: Layout | undefined
  // The place of each window and split of the layout.
  rects = new Map<string, Rect>()
  borders: { split: Split; rect: Rect }[] = []
  windows = new Map<string, DBWindow>()
  // The ids of the window with the keyboard focus and of the window zoomed to the whole screen.
  focused = ''
  zoomed = ''
  // On a phone, the number of the screen that shows, counted from 0, and the tab of each screen.
  shown = 0
  tabs = document.createElement('nav')
  loaded = { views: false, layout: false }
  // The number of layouts written by this client, and the text of the last one.
  written = 0
  echo: unknown = undefined
  // The changes of the windows that undo and redo take back, the latest last.
  undone: Step[] = []
  redone: Step[] = []
  // The views that this client removed, as the workspace kept them, by id: undo and redo add them again.
  removed = new Map<string, unknown>()

  /** The id of a new view of the kind `kind`: the kind and the smallest number that no view of the workspace has, and no view that this client removed, such as `plot2`. */
  newViewId(kind: string) {
    for (let n = 1; ; n++) if (!this.views.has(`${kind}${n}`) && !this.removed.has(`${kind}${n}`)) return `${kind}${n}`
  }
  // The changes of the windows run one after the other, as each may wait for the host; `busy` counts those that wait or run.
  chain = Promise.resolve()
  busy = 0
  screen = document.createElement('div')
  status = document.createElement('footer')
  // Where a window dragged by its title bar would land.
  preview = document.createElement('div')
  // How far the workspace has got: a word, counts and a bar while it works. A click opens the status window.
  work = document.createElement('button')
  // Shows on the button "Pair device" whether the workspace is paired; see `pair.ts`.
  showPairing = () => {}
  // What an empty screen shows: the button that opens a first window.
  blank = document.createElement('button')

  connectedCallback() {
    this.screen.className = 'screen'
    this.preview.className = 'drop'
    this.preview.hidden = true
    this.blank.className = 'blank'
    this.blank.dataset.command = 'window.open-view'
    this.blank.append('Open view', document.createElement('kbd'))
    this.screen.append(this.preview, this.blank)
    // The status bar shows a failure even when the views can't be read, as after a failed opening.
    this.status.append(this.work, notice)
    this.append(this.screen, this.status)
    new ResizeObserver(() => {
      this.render()
      // The screens have another width after the phone turns.
      this.screen.scrollLeft = this.shown * this.screen.clientWidth
    }).observe(this.screen)

    // A command of the project runs on the view of the focused window. The buttons show the keys.
    followProject(ws, () => {
      const view = this.layout && leaves(this.layout).find(leaf => leaf.id === this.focused)?.view
      return view && !terminal(view) ? view : undefined
    }, () => this.render())

    // Follow the views of the workspace.
    ws.subscribe('views', () => this.list())

    // Read the layout at start, and follow it: a script, or this client on another screen, may change it.
    // A workspace without a layout fails the read.
    const read = async () => {
      const written = this.written
      const text = await ws.read(LAYOUT).then(whole, () => null)
      // A layout written here during the read is newer than the answer; its own revision follows.
      if (written !== this.written) return
      // The answer to this client's own write changes nothing; applying it would replace the tree under a drag.
      // TODO: a layout from elsewhere that arrives during a drag still replaces the tree.
      if (text && same(JSON.parse(text), this.echo)) return
      this.layout = text ? (JSON.parse(text) ?? undefined) : undefined
      this.loaded.layout = true
      this.render()
    }
    read()
    ws.subscribe(LAYOUT, read)

    // Follow the status of the workspace. The text and the bar change in place: an element replaced
    // between the press and the release of the mouse would lose the click.
    const words = document.createElement('span')
    const bar = document.createElement('progress')
    this.work.replaceChildren(words, bar)
    this.work.className = 'work'
    this.work.title = 'Status'
    // The status window selects an item in the window used last among those that select items.
    const selectItem = (id: string) => {
      for (const view of this.used()) {
        if (view.selects.of === 'items') return ws.write(view.addresses.selection, [id])
      }
    }
    // Whether computations failed, which the list of errors in the status window shows.
    let errors = false
    this.work.onclick = () => toggleStatus(ws, selectItem, errors)
    commands.set('status.open', { title: 'Status', run: () => toggleStatus(ws, selectItem) })
    commands.set('settings.open', { title: 'Settings', run: () => toggleSettings(ws) })
    // A phone pairs no other device.
    if (!phone) this.showPairing = followPairing(ws)
    ws.subscribe('status', async () => {
      const text = await ws.read('status').then(whole, () => null)
      if (typeof text !== 'string') return
      const s = JSON.parse(text)
      const failed = s.level === 'error'
      errors = failed && s.label === 'Errors'
      const [word, done, all] =
        errors ? ['Errors', s.errors, 0] :
        // Another failure, such as that of a source.
        failed ? [s.label, '', 0] :
        s.finding ? ['Finding', s.sources, 0] :
        s.busy && s.read < s.sources ? ['Reading', s.read, s.sources] :
        s.busy ? ['Processing', s.completed, s.total] :
        ['Ready', s.items, 0]
      words.textContent = all ? `${word} ${done}/${all}` : `${word} ${done}`.trimEnd()
      this.work.title = failed ? s.detail : ''
      bar.hidden = !all
      if (all) Object.assign(bar, { max: all, value: done })
      this.work.classList.toggle('failed', failed)
    })

    // Change the layout around the focused window, as `f` gives it from a copy of the layout and of
    // the focused window. `f` may wait for the host, as when it adds a view, and may move the focus.
    // Undo takes the change back, unless `record` is false or nothing changed.
    const change = (f: (root: Layout, leaf: Leaf) => Layout | undefined | Promise<Layout | undefined>, record = true) =>
      this.queue(async () => {
        const before = this.layout
        const root = before && structuredClone(before)
        const leaf = root && leaves(root).find(leaf => leaf.id === this.focused)
        if (!root || !leaf) return
        const focused = this.focused
        const after = await f(root, leaf)
        if (record && !same(before, after)) this.remember(before, after, [focused, this.focused])
        await this.go(after, before)
      })
    // On an empty screen, a first window shows what `make` gives.
    const first = (make: () => string | Promise<string>) =>
      this.queue(async () => {
        const after = { id: fresh(), view: await make() }
        this.remember(undefined, after, ['', after.id])
        this.focused = after.id
        await this.go(after, undefined)
      })
    const focus = (id: string | undefined) => {
      if (!id || id === this.focused) return
      this.focused = id
      this.zoomed = ''
      this.render()
    }

    // The screen of the window `leaf` on a phone.
    const screenOf = (root: Layout, leaf: Leaf) => screens(root).find(screen => leaves(screen).includes(leaf))!
    // The layout `root` with the window `second` beside `leaf`. On a phone, what is to the right is the next screen.
    const beside = (root: Layout, leaf: Leaf, second: Leaf, direction: Split['split']) =>
      insert(root, phone && direction === 'right' ? screenOf(root, leaf) : leaf, second, direction)

    // The new window shows a copy of the view of the focused window, with its settings, which goes its
    // own way from then on. The copy of a view that selects items shares the selection, so that the
    // windows that show the selected items follow both. A copy that selects parts of data starts
    // with nothing selected. A terminal or a REPL splits into a new one.
    const split = (direction: Split['split']) => () =>
      change(async (root, leaf) => {
        let view = `${leaf.view.split('/')[0]}/${fresh()}`
        if (!terminal(leaf.view)) {
          const reply = await ws.read(`views/${leaf.view}`)
          if (reply.kind !== 'view') return root
          const { id, of } = this.views.get(leaf.view)!.selects
          const { selection: _, ...state } = (reply.view.state ?? {}) as Record<string, unknown>
          reply.view.state = of === 'items' ? { ...state, selection: { address: id } } : state
          view = (await ws.request('views', 'view.add', { view: reply.view, id: this.newViewId(this.views.get(leaf.view)!.kind) })).id
          await this.list()
        }
        const second = { id: fresh(), view }
        this.focused = second.id
        this.zoomed = ''
        return beside(root, leaf, second, direction)
      })
    commands.set('window.split-right', { title: 'Split right', run: split('right') })
    commands.set('window.split-down', { title: 'Split down', run: split('down') })

    // A second window on the same view, or terminal, on the right of the focused one.
    commands.set('window.mirror', {
      title: 'Mirror window',
      run: () =>
        change((root, leaf) => {
          const second = { id: fresh(), view: leaf.view, label: leaf.label }
          this.focused = second.id
          this.zoomed = ''
          return beside(root, leaf, second, 'right')
        }),
    })

    // Run the code of the focused view once, or end that run; and let it run at each change, or only then.
    const running = (run: (view: string, now: { mode: string; state: string }) => unknown) => () => {
      const window = this.windows.get(this.focused)
      if (window?.run) run(window.view!.id, window.run)
    }
    commands.set('view.run', {
      title: 'Run view once',
      run: running((view, { state }) => ws.write(`views/${view}/messages`, { type: state === 'running' ? 'Stop' : 'Run', fields: {} })),
    })
    commands.set('view.continuous', {
      title: 'Run view at each change',
      run: running((view, { mode }) => ws.write(`views/${view}/messages`, { type: mode === 'single' ? 'Start' : 'Stop', fields: {} })),
    })

    // The other side of the split takes the place of the closed window, and the view of the window goes
    // with it, unless another window shows it.
    commands.set('window.close', {
      title: 'Close window',
      run: () =>
        change((root, leaf) => {
          const parent = ancestors(root, leaf.id)![0]
          if (parent) this.focused = leaves(parent.first === leaf ? parent.second : parent.first)[0].id
          this.zoomed = ''
          return remove(root, leaf)
        }),
    })

    // Undo and redo the changes of the windows. A view that a change removed comes back as it was.
    commands.set('window.undo', {
      title: 'Undo',
      run: () =>
        this.queue(async () => {
          const step = this.undone.pop()
          if (!step) return
          this.redone.push(step)
          this.focused = step.focused[0]
          await this.go(step.before, step.after)
        }),
    })
    commands.set('window.redo', {
      title: 'Redo',
      run: () =>
        this.queue(async () => {
          const step = this.redone.pop()
          if (!step) return
          this.undone.push(step)
          this.focused = step.focused[1]
          await this.go(step.after, step.before)
        }),
    })

    commands.set('window.zoom', {
      title: 'Zoom window',
      run: () => {
        this.zoomed = this.zoomed ? '' : this.focused
        this.render()
      },
    })

    // Show what `make` gives in the focused window, in place of what it showed, or in a first window on an empty screen.
    const show = (make: () => string | Promise<string>) => {
      if (!this.layout) return first(make)
      change(async (root, leaf) => {
        leaf.view = await make()
        // A terminal or a REPL keeps its label in each window that shows it.
        leaf.label = leaves(root).find(other => other.view === leaf.view && other !== leaf)?.label
        return root
      })
    }

    // Choose a view, and give it to `show`: under "Running", a terminal or REPL that runs; under
    // "New", a new terminal, REPL or view. Each kind is listed by its name alone; a running terminal
    // or REPL by its own label.
    // A new view can be of each kind that a view type of the host declares and that a renderer of this client draws.
    const open = async (show: (make: () => string | Promise<string>) => void) => {
      const types = await ws.read('viewtypes').then(reply => (reply.kind === 'table' ? reply.table.toArray() : []), () => [])
      // This client chooses the id of the new view. Two view types of one kind are told apart by the name of the type.
      const drawn = types.filter(({ kind }) => renderers.has(kind))
      const kinds = drawn.map(({ type, kind }) => ({
        group: 'New',
        label: kind,
        detail: drawn.filter(other => other.kind === kind).length > 1 ? type : '',
        value: async () => {
          const { id } = await ws.request('views', 'view.add', { type, id: this.newViewId(kind), selection: this.selection() })
          await this.list()
          return id as string
        },
      }))
      // A terminal or a REPL runs while a window shows it.
      const shown = this.layout ? leaves(this.layout) : []
      const running = [...new Set(shown.map(leaf => leaf.view).filter(terminal))].map(view => ({
        group: 'Running',
        label: this.label(shown.find(leaf => leaf.view === view)!),
        detail: view.startsWith('repl/') || view === 'terminal/main' ? 'REPL' : 'terminal',
        value: () => view,
      }))
      // The REPL of the terminal where Julia started and the one where an agent runs code run also when no window shows them.
      const others = []
      for (const [view, label] of !window.databrowserTerminals ? [] : [['terminal/main', 'main REPL'], ['repl/agent', 'agent REPL']]) {
        const running = await ws.read(`${view.replace('repl/', 'terminal/')}/status`).then(reply => whole(reply).state === 'running', () => false)
        if (running && !shown.some(leaf => leaf.view === view)) others.push({ group: 'Running', label, detail: 'REPL', value: () => view })
      }
      const choices: Choice<() => string | Promise<string>>[] = [
        ...running,
        ...others,
        ...(window.databrowserTerminals ? [
          { group: 'New', label: 'terminal', detail: '', value: () => `terminal/${fresh()}` },
          { group: 'New', label: 'REPL', detail: '', value: () => `repl/${fresh()}` },
        ] : []),
        ...kinds,
      ]
      pick('View', choices, show)
    }
    commands.set('window.open-view', { title: 'Open view', run: () => open(show) })
    commands.set('window.add-view', {
      title: 'Open view in a new window',
      run: () =>
        open(make => {
          if (!this.layout) return first(make)
          change(async (root, leaf) => {
            const second = { id: fresh(), view: await make() }
            this.focused = second.id
            this.zoomed = ''
            return beside(root, leaf, second, 'right')
          })
        }),
    })

    // Rename what the focused window shows. A view gets the label in the workspace, for every client; a
    // terminal or a REPL keeps it in the layout. An empty label gives back the automatic one.
    commands.set('window.rename', {
      title: 'Rename window',
      run: () => {
        const view = this.layout && leaves(this.layout).find(leaf => leaf.id === this.focused)?.view
        if (!view) return
        this.windows.get(this.focused)?.rename(label => {
          // The window shows a new label at once; the table `views` brings it, or the default name for an empty label, shortly after.
          if (!terminal(view)) {
            if (label) this.labels.set(view, label)
            this.render()
            return ws.write(`views/${view}/state/label`, label)
          }
          change(root => {
            for (const leaf of leaves(root)) if (leaf.view === view) leaf.label = label || undefined
            return root
          })
        })
      },
    })

    // A terminal or a REPL whose process exited closes its windows.
    this.addEventListener('db-exited', event => {
      const view = this.layout && leaves(this.layout).find(leaf => leaf.id === (event.target as HTMLElement).closest<DBWindow>('db-window')?.dataset.id)?.view
      if (!view) return
      change(root => leaves(root).filter(leaf => leaf.view === view).reduce<Layout | undefined>((rest, leaf) => rest && remove(rest, leaf), root), false)
    })

    // The terminal renderer tells its window the title that the program sets.
    this.addEventListener('db-title', event => {
      const window = (event.target as HTMLElement).closest<DBWindow>('db-window')
      if (!window) return
      window.programTitle = (event as CustomEvent<string>).detail
      this.render()
    })

    // A renderer opens a new view beside its window, of the view type of the kind `kind`, whose inputs
    // follow the addresses `inputs`: a plot window opens the code of its plot, and a code view the value of a variable. Of
    // several view types of one kind, `type` gives the name.
    this.addEventListener('db-open', event => {
      const id = (event.target as HTMLElement).closest<DBWindow>('db-window')?.dataset.id
      const { kind, type: name, label, inputs } = (event as CustomEvent<{ kind: string; type?: string; label?: string; inputs: Record<string, string> }>).detail
      focus(id)
      change(async (root, leaf) => {
        const types = await ws.read('viewtypes').then(reply => (reply.kind === 'table' ? reply.table.toArray() : []))
        const type = types.find(found => found.kind === kind && (!name || found.type.split('.').at(-1) === name))?.type
        if (!type) return root
        const { id: view } = await ws.request('views', 'view.add', { view: { view: { type } }, id: this.newViewId(kind) })
        for (const [name, address] of Object.entries(inputs)) await ws.write(`views/${view}/input/${name}`, address)
        if (label) await ws.write(`views/${view}/state/label`, label)
        await this.list()
        const second = { id: fresh(), view }
        this.focused = second.id
        this.zoomed = ''
        return beside(root, leaf, second, 'right')
      })
    })

    // A code view that shows a file gives the values of its variables for the items selected last.
    this.addEventListener('db-take-items', event => {
      const id = this.windows.get((event.target as HTMLElement).closest<DBWindow>('db-window')?.dataset.id ?? '')?.view?.id
      const selection = this.selection()
      if (id && selection) ws.write(`views/${id}/input/items`, selection)
    })

    // A double click on a title bar, away from its buttons, renames the window. The title bar may have
    // the pointer captured for a drag, so the window is found under the pointer.
    this.addEventListener('dblclick', event => {
      const under = document.elementFromPoint(event.clientX, event.clientY)
      const id = under?.closest('header')?.closest<HTMLElement>('db-window')?.dataset.id
      if (!id || under?.closest('button')) return
      focus(id)
      run('window.rename')
    })

    // Show a new terminal or REPL in a new window below the focused one. Its window starts the shell of the user, or the REPL.
    const start = (kind: 'terminal' | 'repl') => () => {
      const view = `${kind}/${fresh()}`
      if (!this.layout) return first(() => view)
      change((root, leaf) => {
        const second = { id: fresh(), view }
        this.focused = second.id
        this.zoomed = ''
        return insert(root, leaf, second, 'down')
      })
    }
    if (window.databrowserTerminals) {
      commands.set('terminal.new', { title: 'New terminal', run: start('terminal') })
      commands.set('repl.new', { title: 'New REPL', run: start('repl') })
    }

    // The focused window and the window `id` exchange their places; the focus stays with the window that moved.
    const swap = (id: string | undefined) =>
      change((root, leaf) => {
        const other = leaves(root).find(other => other.id === id)
        if (other) [leaf.id, leaf.view, other.id, other.view] = [other.id, other.view, leaf.id, leaf.view]
        return root
      })

    if (phone) {
      // The next screen, or the one before the last screen.
      const joined = (root: Layout, leaf: Leaf) => {
        const all = screens(root)
        const index = all.indexOf(screenOf(root, leaf))
        return all[index + 1] ?? all[index - 1]
      }
      commands.set('screen.join', {
        title: 'Put on the screen beside it',
        run: () =>
          change((root, leaf) => {
            const screen = joined(root, leaf)
            if (!screen) return root
            const neighbor = leaves(screen)[0]
            const rest = remove(root, leaf)!
            return insert(rest, screenOf(rest, neighbor), leaf, 'down')
          }),
      })
      commands.set('screen.leave', {
        title: 'Give a screen of its own',
        run: () =>
          change((root, leaf) => {
            const neighbor = leaves(screenOf(root, leaf)).find(other => other !== leaf)
            if (!neighbor) return root
            const rest = remove(root, leaf)!
            return insert(rest, screenOf(rest, neighbor), leaf, 'right')
          }),
      })
      commands.set('select.several', {
        title: 'Select several',
        run: () => {
          several.on = !several.on
          this.render()
        },
      })
      // The menu of the focused window lists what applies to it.
      commands.set('window.menu', {
        title: 'Menu',
        run: () => {
          const root = this.layout
          const leaf = root && leaves(root).find(leaf => leaf.id === this.focused)
          if (!leaf) return
          const applies: Record<string, boolean> = {
            'window.swap-left': !!neighbor(this.rects, leaf.id, 'left'),
            'window.swap-right': !!neighbor(this.rects, leaf.id, 'right'),
            'screen.join': !!joined(root, leaf),
            'screen.leave': leaves(screenOf(root, leaf)).length > 1,
            'window.undo': this.undone.length > 0,
          }
          const choices = Object.entries(MENU).flatMap(([group, titles]) => Object.entries(titles).map(([value, label]) => ({ group, label, value })))
          pick(this.label(leaf), choices.filter(({ value }) => applies[value] ?? true), run)
        },
      })

      // The window of the screen where a swipe ends takes the focus, and a tap on a tab moves to its screen.
      let swiping = 0
      this.screen.addEventListener('scroll', () => {
        clearTimeout(swiping)
        swiping = window.setTimeout(() => {
          const index = Math.round(this.screen.scrollLeft / this.screen.clientWidth)
          const screen = this.layout && screens(this.layout)[index]
          if (!screen || index === this.shown) return
          this.shown = index
          focus(leaves(screen)[0].id)
        }, 100)
      })
      this.tabs.className = 'tabs'
      this.tabs.addEventListener('click', event => focus((event.target as HTMLElement).closest<HTMLElement>('[data-window]')?.dataset.window))
    }

    for (const direction of ['left', 'down', 'up', 'right'] as Direction[]) {
      commands.set(`window.focus-${direction}`, { title: `Focus ${direction}`, run: () => focus(neighbor(this.rects, this.focused, direction)) })

      commands.set(`window.swap-${direction}`, { title: `Swap ${direction}`, run: () => swap(neighbor(this.rects, this.focused, direction)) })

      // Move the nearest border that separates the focused window from a window beside it, or below it.
      commands.set(`window.resize-${direction}`, {
        title: `Move border ${direction}`,
        run: () =>
          change((root, leaf) => {
            const sideways = direction === 'left' || direction === 'right'
            const border = ancestors(root, leaf.id)!.find(split => (split.split === 'right') === sideways)
            const step = direction === 'right' || direction === 'down' ? 0.05 : -0.05
            if (border) border.ratio = Math.min(0.9, Math.max(0.1, border.ratio + step))
            return root
          }),
      })
    }

    // A window takes the focus when the keyboard focus enters it, also when it enters a page shown by its view.
    const entered = () => focus(document.activeElement?.closest<HTMLElement>('db-window')?.dataset.id)
    this.addEventListener('focusin', entered)
    window.addEventListener('blur', entered)

    // A button runs its command on the window it belongs to.
    this.addEventListener('click', event => {
      const button = (event.target as HTMLElement).closest<HTMLElement>('[data-command]')
      if (!button) return
      const window = button.closest<HTMLElement>('db-window') ?? this.windows.get(this.focused)
      window?.focus()
      run(button.dataset.command!)
    })

    // Dragging a border resizes its split. Dragging a title bar moves its window: a preview shows where
    // the window lands, and the drop puts it beside a window, beside the whole screen, or in the place of a window.
    let border: { split: Split; rect: Rect } | undefined
    // The layout before a border moved, for undo.
    let resized: Layout | undefined
    let carried: { id: string; x: number; y: number } | undefined
    // Where the carried window lands: the side of the window `id`, or of the screen when `id` is empty, or the place of the window `id`.
    let drop: { id: string; side: Direction } | { id: string; side: 'centre' } | undefined
    const end = () => {
      carried = drop = undefined
      this.preview.hidden = true
      this.classList.remove('dragging')
      for (const window of this.windows.values()) window.classList.remove('carried')
    }
    // Dragging the button of an input draws a wire from it. Dropped on a window whose view selects
    // items, the input follows that selection, and the input of a code view follows the code of the view in
    // that window. A click without a drag opens the same choices as a list.
    const wire = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
    wire.classList.add('wire')
    wire.innerHTML = '<line/>'
    wire.style.display = 'none'
    this.screen.append(wire)
    let wiring: { id: string; x: number; y: number; target?: string } | undefined
    const unwire = () => {
      wiring = undefined
      wire.style.display = 'none'
      for (const window of this.windows.values()) window.classList.remove('wire-source', 'wire-target')
    }
    this.addEventListener('pointerdown', event => {
      const button = (event.target as HTMLElement).closest('header .wire')
      const id = button?.closest<DBWindow>('db-window')?.id
      if (!button || !id) return
      event.stopPropagation()
      const box = button.getBoundingClientRect()
      wiring = { id, x: box.left + box.width / 2, y: box.top + box.height / 2 }
      this.setPointerCapture(event.pointerId)
    })
    this.addEventListener('pointermove', event => {
      if (!wiring) return
      if (wire.style.display === 'none' && Math.hypot(event.clientX - wiring.x, event.clientY - wiring.y) < 4) return
      wire.style.display = ''
      const own = this.screen.getBoundingClientRect()
      wire.firstElementChild!.setAttribute('x1', String(wiring.x - own.left))
      wire.firstElementChild!.setAttribute('y1', String(wiring.y - own.top))
      wire.firstElementChild!.setAttribute('x2', String(event.clientX - own.left))
      wire.firstElementChild!.setAttribute('y2', String(event.clientY - own.top))
      const under = document.elementsFromPoint(event.clientX, event.clientY).find(el => el instanceof DBWindow) as DBWindow | undefined
      wiring.target = under && this.offered(wiring.id, under.id) ? under.id : undefined
      for (const window of this.windows.values()) {
        window.classList.toggle('wire-source', window.id === wiring.id)
        window.classList.toggle('wire-target', window.id === wiring.target)
      }
    })
    this.addEventListener('pointerup', () => {
      if (!wiring) return
      const { id, target } = wiring
      const dragged = wire.style.display !== 'none'
      unwire()
      if (dragged) {
        if (target) this.wire(id, this.offered(id, target))
        return
      }
      const code = this.views.get(id)?.kind === 'code'
      const choices = [
        ...(code ? [] : [{ label: 'Keep the items shown now', hint: this.source(id) === 'fixed' ? '✓' : '', value: undefined as string | undefined }]),
        ...[...this.views.values()]
          .filter(view => this.offered(id, view.id))
          .map(view => ({ label: `${code ? 'Code of' : 'Follow'} ${this.labels.get(view.id) ?? view.id}`, detail: view.kind, hint: this.source(id) === (this.labels.get(view.id) ?? view.id) ? '✓' : '', value: this.offered(id, view.id) })),
      ]
      if (!code) return pick('Take items from', choices, source => this.wire(id, source))
      // A code view also has the items that its code runs on, for the values of the variables.
      const items = this.views.get(id)!.follows.items
      const show = choices.map(choice => ({ ...choice, group: 'Show', value: () => this.wire(id, choice.value) }))
      const run = [...this.views.values()].filter(view => this.selectionOf(view.id)).map(view => ({
        group: 'Run it on', label: `Selection of ${this.labels.get(view.id) ?? view.id}`, detail: view.kind,
        hint: items && view.selects.id === items ? '✓' : '',
        value: () => ws.write(`views/${id}/input/items`, this.selectionOf(view.id)),
      }))
      const own = { group: 'Run it on', label: 'The items of its view', detail: '', hint: items ? '' : '✓', value: () => ws.write(`views/${id}/input/items`, null) }
      pick<() => unknown>('Code', [...show, own, ...run], choose => choose())
    })
    this.addEventListener('pointercancel', unwire)
    document.addEventListener(
      'keydown',
      event => {
        if (!wiring || event.key !== 'Escape') return
        event.stopPropagation()
        unwire()
      },
      true,
    )

    this.addEventListener('pointerdown', event => {
      const target = event.target as HTMLElement
      if (target.closest('button')) return
      border = this.borders[Number(target.closest<HTMLElement>('.border')?.dataset.index)]
      if (border) resized = structuredClone(this.layout)
      // A window moves only when another window is on screen beside it.
      const id = target.closest('header')?.closest<HTMLElement>('db-window')?.dataset.id
      if (id && this.layout && isSplit(this.layout) && !this.zoomed && !phone) carried = { id, x: event.clientX, y: event.clientY }
      if (border || carried) this.setPointerCapture(event.pointerId)
    })
    this.addEventListener('pointermove', event => {
      const box = this.screen.getBoundingClientRect()
      const x = (event.clientX - box.left) / box.width
      const y = (event.clientY - box.top) / box.height
      if (border) {
        const { split, rect } = border
        const [at, start, size] = split.split === 'right' ? [x, rect.x, rect.w] : [y, rect.y, rect.h]
        split.ratio = Math.min(0.9, Math.max(0.1, (at - start) / size))
        this.render()
      }

      // A drag starts once the pointer has moved 4 pixels, so that a click on a title bar stays a click.
      if (!carried || (!this.classList.contains('dragging') && Math.hypot(event.clientX - carried.x, event.clientY - carried.y) < 4)) return
      this.classList.add('dragging')
      this.windows.get(carried.id)?.classList.add('carried')

      // Within 24 pixels of an edge of the screen, the window goes to that side of the whole screen.
      // Over another window, it goes to the side of that window nearest the pointer, or, in its middle half, takes its place.
      const nearest = (edges: Record<Direction, number>) => (Object.keys(edges) as Direction[]).reduce((a, b) => (edges[a] <= edges[b] ? a : b))
      const edges = { left: x * box.width, right: (1 - x) * box.width, up: y * box.height, down: (1 - y) * box.height }
      const [id, rect] = [...this.rects].find(([, r]) => x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h) ?? []
      const sides = rect && { left: (x - rect.x) / rect.w, right: (rect.x + rect.w - x) / rect.w, up: (y - rect.y) / rect.h, down: (rect.y + rect.h - y) / rect.h }
      if (edges[nearest(edges)] < 24) drop = { id: '', side: nearest(edges) }
      else if (id && sides && id !== carried.id) drop = { id, side: sides[nearest(sides)] < 0.25 ? nearest(sides) : 'centre' }
      else drop = undefined

      // The preview covers the place the window would take: half of the window or of the screen, or the whole window.
      const area = (drop?.id && this.rects.get(drop.id)) || { x: 0, y: 0, w: 1, h: 1 }
      const halves = {
        left: { ...area, w: area.w / 2 },
        right: { ...area, x: area.x + area.w / 2, w: area.w / 2 },
        up: { ...area, h: area.h / 2 },
        down: { ...area, y: area.y + area.h / 2, h: area.h / 2 },
        centre: area,
      }
      const place = halves[drop?.side ?? 'centre']
      this.preview.hidden = !drop
      Object.assign(this.preview.style, { left: `${place.x * 100}%`, top: `${place.y * 100}%`, width: `${place.w * 100}%`, height: `${place.h * 100}%` })
    })
    this.addEventListener('pointerup', () => {
      // The moved window keeps the focus. It leaves its place to the other side of its split, then splits the window or the screen under it.
      if (carried && drop) this.focused = carried.id
      if (drop?.side === 'centre') swap(drop.id)
      else if (drop) {
        const { id, side } = drop
        change((root, leaf) => {
          const rest = remove(root, leaf)!
          const target = id ? leaves(rest).find(other => other.id === id) : rest
          return target ? insert(rest, target, leaf, side) : root
        })
      }
      // The border moved on screen during the drag; the workspace gets the layout once, at the end.
      if (border && !same(resized, this.layout)) {
        this.remember(resized, this.layout, [this.focused, this.focused])
        this.store()
      }
      border = undefined
      end()
    })
    this.addEventListener('pointercancel', end)
    // Escape ends a drag and leaves the window where it was.
    document.addEventListener(
      'keydown',
      event => {
        if (!carried || event.key !== 'Escape') return
        event.stopPropagation()
        end()
      },
      true,
    )
  }

  // Run `f` after the changes of the windows before it.
  queue(f: () => Promise<void>) {
    this.busy++
    this.chain = this.chain
      .then(f)
      .catch(error => console.error(error))
      .finally(() => {
        this.busy--
        this.render()
      })
  }

  // Keep a change of the windows for undo. A new change empties the list of redo.
  remember(before: Layout | undefined, after: Layout | undefined, focused: [string, string]) {
    this.undone.push({ before: before && structuredClone(before), after: after && structuredClone(after), focused })
    this.redone = []
  }

  // Show the layout `after` in place of `before`, and store it in the workspace. A view lives while a
  // window shows it: the workspace gets back each view that `after` shows and `before` did not, as
  // this client removed it, and loses each view that only `before` showed. A terminal or a REPL that
  // no window shows any more stops, as a terminal stops when its last tab closes.
  async go(after: Layout | undefined, before: Layout | undefined) {
    const views = (layout: Layout | undefined) => new Set(layout ? leaves(layout).map(leaf => leaf.view).filter(view => !terminal(view)) : [])
    const [had, has] = [views(before), views(after)]
    // The windows of a view show it once the list of views has it.
    const back = [...has].filter(id => !had.has(id) && !this.views.has(id) && this.removed.has(id))
    // With `replace`, the host takes a view whose selection other views still use.
    for (const id of back) await ws.request('views', 'view.add', { view: this.removed.get(id), id, replace: true }).then(() => this.removed.delete(id), error => console.error(error))
    if (back.length) await this.list()

    const running = new Set(this.layout ? leaves(this.layout).map(leaf => leaf.view).filter(terminal) : [])
    this.layout = after && structuredClone(after)
    for (const leaf of after ? leaves(after) : []) running.delete(leaf.view)
    for (const view of running) ws.request(view, `${view.split('/')[0]}.stop`, {}).catch(() => {})
    this.store()
    this.render()

    // A view that the host could not remove gets a window again.
    const gone = [...had].filter(id => !has.has(id) && this.views.has(id))
    for (const id of gone) await ws.request(`views/${id}`, 'view.remove').then(view => this.removed.set(id, view), error => console.error(error))
    if (gone.length) await this.list()
  }

  // The views of the workspace, those that had the keyboard focus first, the latest first.
  used(): DeclaredView[] {
    return [...new Set([...this.recent, ...this.views.keys()])].flatMap(id => this.views.get(id) ?? [])
  }

  // The id of the selection that a new view in the focused window uses: the one that the view it
  // replaces follows, or else the one that the window used last before it follows or selects items
  // in. The selection of a view that leaves with its last window does not count.
  selection(): string | undefined {
    const all = this.layout ? leaves(this.layout) : []
    const replaced = all.find(leaf => leaf.id === this.focused)?.view
    const closing = all.filter(leaf => leaf.view === replaced).length === 1
    for (const view of this.used()) {
      const followed = Object.values(view.follows)[0]
      if (followed && this.selects(followed)) return followed
      if (view.selects.of === 'items' && !(view.id === replaced && closing)) return view.selects.id
    }
  }

  // Whether a view selects items in the selection with the id `id`.
  selects(id: string): boolean {
    return [...this.views.values()].some(view => view.selects.id === id && view.selects.of === 'items')
  }

  // What the view `id` follows: the label of the view whose selection, output or code it follows, the
  // address of a file, or `fixed` when it keeps its items.
  source(id: string): string {
    const { kind, follows = {} } = this.views.get(id) ?? {}
    const followed = kind === 'code' ? follows.code : Object.values(follows)[0]
    if (followed === undefined) return kind === 'code' ? '' : 'fixed'
    const views = [...this.views.values()].filter(view => view.selects.id === followed && view.selects.of === 'items')
    const owner = views.find(view => view.id === followed) ?? views[0] ?? this.views.get(/^views\/([^/]+)\//.exec(followed)?.[1] ?? '')
    return owner ? (this.labels.get(owner.id) ?? owner.id) : followed
  }

  // The address of the selection of items of the view `id`, or nothing when it selects no items.
  selectionOf(id: string): string | undefined {
    const view = this.views.get(id)
    return view?.selects.of === 'items' ? `${view.output}/selection` : undefined
  }

  // The address in the view `target` that the wire of the view `id` can follow: its code for a code view, and
  // else its selection of items. Nothing when it has none, or when both are one view.
  offered(id: string, target: string): string | undefined {
    if (id === target || !this.views.has(target)) return
    return this.views.get(id)?.kind === 'code' ? `views/${target}/code` : this.selectionOf(target)
  }

  // Make the input of the view `id` follow the address `source`, or keep the items that it shows now,
  // when `source` is undefined.
  async wire(id: string, source: string | undefined) {
    const view = this.views.get(id)
    const input = view && inputOf(view)
    if (!input) return
    if (source === undefined) {
      const reply = await ws.read(input, { columns: ['id'] })
      const ids: string[] = reply.kind === 'items' || reply.kind === 'table' ? reply.table.getChild('id')!.toArray() : []
      await ws.write(input, ids.map(x => at('items', x)))
    } else await ws.write(input, source)
    await this.list()
  }

  // The label of what the window `leaf` shows. A terminal or a REPL without one shows the title
  // that its program sets, as shells do, or else what it is: the REPLs of the layout are numbered in
  // the order of their first window.
  label(leaf: Leaf): string {
    if (!terminal(leaf.view)) return this.labels.get(leaf.view) ?? leaf.view
    const repls = [...new Set((this.layout ? leaves(this.layout) : []).map(other => other.view).filter(view => view.startsWith('repl/')))]
    const number = repls.indexOf(leaf.view) + 1
    return leaf.label || this.windows.get(leaf.id)?.programTitle ||
      (leaf.view === 'terminal/main' ? 'main REPL' : leaf.view === 'repl/agent' ? 'agent REPL' : leaf.view.startsWith('repl/') ? `REPL ${number || ''}`.trim() : 'terminal')
  }

  // Read the views of the workspace, and show them.
  async list() {
    const views = await readViews(ws)
    this.views = new Map(views.map(({ view }) => [view.id, view]))
    this.labels = new Map(views.map(({ view, label }) => [view.id, label]))
    this.loaded.views = true
    this.render()
  }

  store() {
    this.written++
    this.echo = this.layout ? structuredClone(this.layout) : null
    ws.write(LAYOUT, this.layout ?? null)
  }

  // Put every window and border of the layout in its place, and close the windows that left the layout.
  render() {
    if (!this.loaded.views || !this.loaded.layout) return

    // Every view of the workspace has a window, and every window shows a view of the workspace, a
    // terminal or a REPL. A view that a script adds gets a window, which takes half of the largest
    // window, and the windows of a view that a script removes close. The first window of a view is
    // `w-<view>`. While a change of the windows runs, its views and its windows wait for each other.
    // TODO: two clients that show one layout both give a window to a view that a script adds.
    if (!this.busy) {
      let layout = this.layout
      for (const leaf of layout ? leaves(layout) : []) if (!terminal(leaf.view) && !this.views.has(leaf.view)) layout = layout && remove(layout, leaf)
      const shown = new Set(layout ? leaves(layout).map(leaf => leaf.view) : [])
      for (const view of this.views.keys()) {
        if (shown.has(view)) continue
        const taken = layout ? leaves(layout).some(leaf => leaf.id === `w-${view}`) : false
        const leaf = { id: taken ? fresh() : `w-${view}`, view }
        if (!layout) {
          layout = leaf
          continue
        }
        // On a phone, it gets a screen of its own.
        if (phone) {
          layout = insert(layout, layout, leaf, 'right')
          continue
        }
        const rects = new Map<string, Rect>()
        place(layout, { x: 0, y: 0, w: 1, h: 1 }, rects, [])
        const [id, { w, h }] = [...rects].reduce((a, b) => (b[1].w * b[1].h > a[1].w * a[1].h ? b : a))
        layout = insert(layout, leaves(layout).find(leaf => leaf.id === id)!, leaf, w * this.screen.clientWidth >= h * this.screen.clientHeight ? 'right' : 'down')
      }
      if (layout !== this.layout) {
        this.layout = layout
        this.store()
      }
    }

    this.rects.clear()
    this.borders = []
    const all = this.layout ? leaves(this.layout) : []
    const areas = this.layout ? (phone ? screens(this.layout) : [this.layout]) : []
    areas.forEach((area, x) => place(area, { x, y: 0, w: 1, h: 1 }, this.rects, this.borders))
    if (!this.rects.has(this.focused)) this.focused = all[0]?.id ?? ''
    const used = all.find(leaf => leaf.id === this.focused)?.view
    if (used && this.recent[0] !== used) this.recent = [used, ...this.recent.filter(id => id !== used)]
    if (!this.rects.has(this.zoomed)) this.zoomed = ''
    this.blank.hidden = all.length > 0

    // Each edge is rounded to a whole pixel, and windows leave one pixel between them for the line.
    const width = this.screen.clientWidth
    const height = this.screen.clientHeight
    const box = (el: HTMLElement, left: number, top: number, right: number, bottom: number) =>
      Object.assign(el.style, { left: `${left}px`, top: `${top}px`, width: `${right - left}px`, height: `${bottom - top}px` })
    for (const leaf of all) {
      let window = this.windows.get(leaf.id)
      if (!window) {
        window = document.createElement('db-window') as DBWindow
        window.dataset.id = leaf.id
        this.windows.set(leaf.id, window)
        this.screen.append(window)
      }
      // A window shows a view of the workspace, or a terminal or a REPL, which the terminal renderer draws.
      window.show(leaf.view, terminal(leaf.view) ? { id: leaf.view, kind: 'terminal', output: '', inputs: {}, addresses: {}, follows: {}, selects: { id: '', of: 'parts' } } : this.views.get(leaf.view))
      window.name(this.label(leaf))
      if (!terminal(leaf.view)) window.source(this.source(leaf.view))
      const { x, y, w, h } = this.zoomed === leaf.id ? { x: 0, y: 0, w: 1, h: 1 } : this.rects.get(leaf.id)!
      box(window, Math.round(x * width), Math.round(y * height), Math.round((x + w) * width) - (x + w < 1 ? 1 : 0), Math.round((y + h) * height) - (y + h < 1 ? 1 : 0))
      window.hidden = this.zoomed !== '' && this.zoomed !== leaf.id
      window.classList.toggle('focused', leaf.id === this.focused)
      for (const [name, on] of [['window.zoom', this.zoomed === leaf.id], ['select.several', several.on]] as const) {
        const button = window.querySelector(`[data-command="${name}"]`)
        if (button) button.ariaPressed = String(on)
      }
    }
    for (const [id, window] of this.windows) {
      if (this.rects.has(id)) continue
      window.close()
      this.windows.delete(id)
    }

    // A border is a strip over the line between the two sides of a split, wide enough to grab.
    for (const old of this.screen.querySelectorAll('.border')) old.remove()
    this.borders.forEach(({ split, rect: { x, y, w, h } }, index) => {
      const border = document.createElement('div')
      border.className = `border ${split.split}`
      border.dataset.index = String(index)
      border.hidden = this.zoomed !== ''
      if (split.split === 'right') box(border, Math.round((x + w * split.ratio) * width) - 4, Math.round(y * height), Math.round((x + w * split.ratio) * width) + 3, Math.round((y + h) * height))
      else box(border, Math.round(x * width), Math.round((y + h * split.ratio) * height) - 4, Math.round((x + w) * width), Math.round((y + h * split.ratio) * height) + 3)
      this.screen.append(border)
    })

    if (phone) this.renderScreens(areas)
    // The status bar shows the work of the workspace and opens the command palette.
    else {
      this.status.innerHTML = `<button data-command="device.pair">${DEVICE} Pair device</button><button data-command="palette.open">Commands</button>`
      this.status.lastElementChild!.append(Object.assign(document.createElement('kbd'), { textContent: keyOf('palette.open') ?? '' }))
      this.status.prepend(this.work, notice)
      this.showPairing()
    }
    // Each button names its command and its key.
    for (const button of this.querySelectorAll<HTMLElement>('[data-command]')) {
      const name = button.dataset.command!
      button.title = [commands.get(name)?.title, keyOf(name)].filter(Boolean).join(' · ')
    }
    this.blank.lastElementChild!.textContent = keyOf('window.open-view') ?? ''

    // The focused window holds the keyboard focus, unless the picker, the status or the settings have it.
    const window = this.windows.get(this.focused)
    if (window && !window.contains(document.activeElement) && !document.querySelector('db-picker, db-status:focus-within, db-settings:focus-within')) window.focus({ preventScroll: true })
  }

  // On a phone, draw the bar with a tab for each screen of `all`, and show the screen of the focused window.
  renderScreens(all: Layout[]) {
    const shown = Math.max(0, all.findIndex(area => leaves(area).some(leaf => leaf.id === this.focused)))
    // A tab that is replaced under a finger loses the tap, so the tabs stay as long as nothing changed.
    const tabs = all.map((area, index) => {
      const tab = document.createElement('button')
      tab.dataset.window = leaves(area)[0].id
      tab.textContent = leaves(area).map(leaf => this.label(leaf)).join(' + ')
      if (index === shown) tab.ariaCurrent = 'page'
      return tab
    })
    if (tabs.length !== this.tabs.children.length || tabs.some((tab, index) => !tab.isEqualNode(this.tabs.children[index]))) this.tabs.replaceChildren(...tabs)
    if (!this.tabs.isConnected) {
      const add = document.createElement('button')
      add.className = 'add'
      add.dataset.command = 'window.add-view'
      add.innerHTML = icon('<path d="M6 2v8M2 6h8"/>')
      this.status.replaceChildren(this.work, notice, this.tabs, add)
    }
    if (shown === this.shown) return
    this.shown = shown
    this.tabs.children[shown]?.scrollIntoView({ inline: 'nearest', block: 'nearest' })
    this.screen.scrollTo({ left: shown * this.screen.clientWidth, behavior: 'smooth' })
  }
}

customElements.define('db-window', DBWindow)
if (window.databrowserPictures) {
  document.body.replaceChildren()
  // One window in the corner of the page shows each view. `style.css` hides its title bar.
  const window = document.createElement('db-window') as DBWindow
  document.body.append(window)
  givePictures(ws, async (ws, { view: id, width, height }) => {
    Object.assign(window.style, { left: '0', top: '0', width: `${width}px`, height: `${height}px` })
    window.ws = ws
    window.show(id, (await readViews(ws)).find(({ view }) => view.id === id)?.view)
    await window.drawing
  })
} else {
  loadMods(ws)
  customElements.define('db-tiling', DBTiling)
}
