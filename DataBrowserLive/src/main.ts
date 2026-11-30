// The shell: a tiling window system. Windows divide the screen and each shows one view of the
// workspace. The layout, a tree of splits, is stored in the workspace at the address `layout`.
// TODO: detach a window into an OS window, and show a layout inside a window.
// TODO: the zoomed window and the focused window are kept by each client and lost at a restart.

import './style.css'
import './table'
import './tree'
import './plot'
import './value'
import './terminal'
import { connect, whole, type Runtime } from './runtime'
import { renderers, type View } from './renderer'
import { commands, keyOf, run } from './commands'
import { pick } from './picker'
import { toggleStatus } from './status'
import { ancestors, insert, isSplit, leaves, neighbor, place, remove, tile, type Direction, type Layout, type Leaf, type Rect, type Split } from './layout'

// Whether two JSON values are equal, whatever the order of their keys.
const same = (a: any, b: any): boolean =>
  a === b ||
  (!!a && !!b && typeof a === 'object' && typeof b === 'object' &&
    Object.keys(a).length === Object.keys(b).length && Object.keys(a).every(key => same(a[key], b[key])))

const rt = connect()

// The drawing of each button: 12 by 12, in the color of the text.
const icon = (path: string) => `<svg viewBox="0 0 12 12" width="12" height="12" fill="none" stroke="currentColor">${path}</svg>`
const buttons = Object.entries({
  'window.split-right': icon('<rect x="1.5" y="2.5" width="9" height="7" rx="1"/><path d="M6 2.5v7"/>'),
  'window.split-down': icon('<rect x="1.5" y="2.5" width="9" height="7" rx="1"/><path d="M1.5 6h9"/>'),
  'window.zoom': icon('<path d="M7 1.5h3.5V5M5 10.5H1.5V7M10.5 1.5 7 5M1.5 10.5 5 7"/>'),
  'window.close': icon('<path d="M3 3l6 6M9 3l-6 6"/>'),
})

/** A window: one view on screen, under a thin title bar with the view's label and kind. */
class DBWindow extends HTMLElement {
  stops: (() => void)[] = []
  declared = ''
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
  show(id: string, view: View | undefined) {
    const declared = JSON.stringify(view ?? id)
    if (declared === this.declared) return
    this.declared = declared
    for (const stop of this.stops.splice(0)) stop()

    const title = document.createElement('header')
    const body = document.createElement('div')
    title.innerHTML =
      `<button class="view" data-command="window.open-view"></button><span class="kind"></span>` +
      buttons.map(([name, drawing]) => `<button data-command="${name}">${drawing}</button>`).join('')
    title.querySelector('.kind')!.textContent = view?.kind ?? 'Missing'
    this.tabIndex = 0
    this.replaceChildren(title, body)
    // A kind without a renderer shows its name.
    const draw = view && renderers.get(view.kind)
    if (!draw) {
      body.className = 'empty'
      body.textContent = view?.kind ?? ''
      return
    }
    // The renderer's subscriptions end when the window closes.
    const subscribe: Runtime['subscribe'] = (address, f) => {
      const stop = rt.subscribe(address, f)
      this.stops.push(stop)
      return stop
    }
    draw(body, { subscribe, read: rt.read, write: rt.write, request: rt.request }, view)
  }

  // Closing a window leaves the view and its state alone.
  close() {
    for (const stop of this.stops) stop()
    this.remove()
  }
}

/** The tiling layout: it divides the screen among windows, as the tree of splits at the address `layout` says. */
class DBTiling extends HTMLElement {
  views = new Map<string, View>()
  // The label of each view, by its id.
  labels = new Map<string, string>()
  // The layout stored in the workspace. Until the workspace has one, every view gets a window.
  layout: Layout | undefined
  // The layout on screen, and the place of each of its windows and splits.
  root: Layout | undefined
  rects = new Map<string, Rect>()
  borders: { split: Split; rect: Rect }[] = []
  windows = new Map<string, DBWindow>()
  // The ids of the window with the keyboard focus and of the window zoomed to the whole screen.
  focused = ''
  zoomed = ''
  loaded = { views: false, layout: false }
  // The number of layouts written by this client, and the text of the last one.
  written = 0
  echo: unknown = undefined
  screen = document.createElement('div')
  status = document.createElement('footer')
  // Where a window dragged by its title bar would land.
  preview = document.createElement('div')
  // How far the workspace has got: a word, counts and a bar while it works. A click opens the status window.
  work = document.createElement('button')

  connectedCallback() {
    this.screen.className = 'screen'
    this.preview.className = 'drop'
    this.preview.hidden = true
    this.screen.append(this.preview)
    this.append(this.screen, this.status)
    new ResizeObserver(() => this.render()).observe(this.screen)

    // Follow the views of the workspace.
    rt.subscribe('views', () => this.list())

    // Read the layout at start, and follow it: another client of the workspace may change it.
    // A workspace without a layout fails the read.
    const read = async () => {
      const written = this.written
      const text = await rt.read('layout').then(whole, () => null)
      // A layout written here during the read is newer than the answer; its own revision follows.
      if (written !== this.written) return
      // The answer to this client's own write changes nothing; applying it would replace the tree under a drag.
      // TODO: a layout from another client that arrives during a drag still replaces the tree.
      if (text && same(JSON.parse(text), this.echo)) return
      this.layout = text ? JSON.parse(text) : undefined
      this.loaded.layout = true
      this.render()
    }
    read()
    rt.subscribe('layout', read)

    // Follow the status of the workspace.
    this.work.className = 'work'
    this.work.title = 'Status'
    this.work.onclick = () => toggleStatus(rt, this.work.classList.contains('failed'))
    commands.set('status.open', { title: 'Status', run: () => toggleStatus(rt) })
    rt.subscribe('status', async () => {
      const text = await rt.read('status').then(whole, () => null)
      if (typeof text !== 'string') return
      const s = JSON.parse(text)
      const [word, done, all] =
        s.finding ? ['Finding', s.sources, 0] :
        s.busy && s.read < s.sources ? ['Reading', s.read, s.sources] :
        s.busy ? ['Processing', s.completed, s.total] :
        s.errors ? ['Errors', s.errors, 0] : ['Ready', s.items, 0]
      this.work.textContent = all ? `${word} ${done}/${all}` : `${word} ${done}`
      if (all) this.work.append(Object.assign(document.createElement('progress'), { max: all, value: done }))
      this.work.classList.toggle('failed', !s.busy && s.errors > 0)
    })

    // Change the layout around the focused window, show it, and store it in the workspace. A terminal
    // or a REPL that no window shows any more stops, as a terminal stops when its last tab closes.
    const change = (f: (root: Layout, leaf: Leaf) => Layout) => {
      const leaf = this.root && leaves(this.root).find(leaf => leaf.id === this.focused)
      if (!this.root || !leaf) return
      const terminals = leaves(this.root).filter(leaf => /^(terminal|repl)\//.test(leaf.view))
      this.layout = f(this.root, leaf)
      const kept = new Set(leaves(this.layout).map(leaf => leaf.view))
      for (const { view } of terminals) if (!kept.has(view)) rt.request(view, `${view.split('/')[0]}.stop`, {}).catch(() => {})
      this.store()
      this.render()
    }
    // Close every window of `view`. When one of them is the only window, it shows the first other view of the workspace instead.
    const unshow = (view: string) =>
      change(root => {
        const other = [...this.views.keys()].find(id => id !== view)
        for (const leaf of leaves(root)) {
          if (leaf.view !== view) continue
          if (!isSplit(root)) return other ? { id: leaf.id, view: other } : root
          root = remove(root, leaf)
        }
        return root
      })
    const focus = (id: string | undefined) => {
      if (!id || id === this.focused) return
      this.focused = id
      this.zoomed = ''
      this.render()
    }

    // The new window shows the same view, as a split does in Vim, and takes the focus.
    const split = (direction: Split['split']) => () =>
      change((root, leaf) => {
        const second = { id: crypto.randomUUID().slice(0, 8), view: leaf.view, label: leaf.label }
        this.focused = second.id
        this.zoomed = ''
        return insert(root, leaf, second, direction)
      })
    commands.set('window.split-right', { title: 'Split right', run: split('right') })
    commands.set('window.split-down', { title: 'Split down', run: split('down') })

    // The other side of the split takes the place of the closed window. The last window stays.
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

    commands.set('window.zoom', {
      title: 'Zoom window',
      run: () => {
        this.zoomed = this.zoomed ? '' : this.focused
        this.render()
      },
    })

    // Show `view` in the focused window, or in a first window when the screen has none.
    const show = (view: string) => {
      if (!this.root) {
        this.layout = { id: crypto.randomUUID().slice(0, 8), view }
        this.store()
        return this.render()
      }
      change((root, leaf) => {
        leaf.view = view
        // A terminal or a REPL keeps its label in each window that shows it.
        leaf.label = leaves(root).find(other => other.view === view && other !== leaf)?.label
        return root
      })
    }

    // Open a view, a running terminal or REPL, or a new one, in the focused window. Views with no window come first.
    // A new view can be of each kind that a view type of the host declares and that a renderer of this client draws.
    commands.set('window.open-view', {
      title: 'Open view',
      run: async () => {
        const types = await rt.read('viewtypes').then(reply => (reply.kind === 'table' ? reply.table.toArray() : []), () => [])
        const shown = this.root ? leaves(this.root).map(leaf => leaf.view) : []
        const windows = (id: string) => shown.filter(view => view === id).length
        const views = [...this.views.values()]
          .sort((a, b) => windows(a.id) - windows(b.id))
          .map(view => ({ label: this.labels.get(view.id) ?? view.id, detail: view.kind, hint: windows(view.id) ? '' : 'No window', value: () => show(view.id) }))
        // A terminal or a REPL runs while a window shows it.
        const running = [...new Set(shown.filter(view => /^(terminal|repl)\//.test(view)))].map(view => ({
          label: this.label(leaves(this.root!).find(leaf => leaf.view === view)!),
          detail: view.startsWith('repl/') ? 'REPL' : 'terminal',
          value: () => show(view),
        }))
        // The host gives the id of the new view; the window shows it once the list of views has it.
        // Two view types of one kind are told apart by the name of the type.
        const drawn = types.filter(({ kind }) => renderers.has(kind))
        const fresh = drawn.map(({ type, kind }) => ({
          label: `New ${kind}`,
          detail: drawn.filter(other => other.kind === kind).length > 1 ? type : kind,
          value: async () => {
            const { id } = await rt.request('views', 'view.add', { type })
            await this.list()
            show(id)
          },
        }))
        const id = crypto.randomUUID().slice(0, 8)
        const choices = [
          ...views,
          ...running,
          ...fresh,
          { label: 'New terminal', detail: 'terminal', value: () => show(`terminal/${id}`) },
          { label: 'New REPL', detail: 'REPL', value: () => show(`repl/${id}`) },
        ]
        pick('View', choices, chosen => chosen())
      },
    })

    // Remove the view of the focused window from the workspace, for every client. Its windows close.
    commands.set('view.remove', {
      title: 'Remove view',
      run: () => {
        const view = this.root && leaves(this.root).find(leaf => leaf.id === this.focused)?.view
        if (!view || /^(terminal|repl)\//.test(view)) return
        // A view that the host could not remove keeps its windows.
        rt.request(`view/${view}`, 'view.remove').then(() => unshow(view), error => console.error(error))
      },
    })

    // Rename what the focused window shows. A view gets the label in the workspace, for every client; a
    // terminal or a REPL keeps it in the layout. An empty label gives back the automatic one.
    commands.set('window.rename', {
      title: 'Rename window',
      run: () => {
        const view = this.root && leaves(this.root).find(leaf => leaf.id === this.focused)?.view
        if (!view) return
        this.windows.get(this.focused)?.rename(label => {
          // The window shows the label of a view at once; the table `views` brings it back shortly after.
          if (!/^(terminal|repl)\//.test(view)) {
            this.labels.set(view, label || view)
            this.render()
            return rt.write(`view/${view}/label`, label)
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
      const view = this.root && leaves(this.root).find(leaf => leaf.id === (event.target as HTMLElement).closest<DBWindow>('db-window')?.dataset.id)?.view
      if (view) unshow(view)
    })

    // The terminal renderer tells its window the title that the program sets.
    this.addEventListener('db-title', event => {
      const window = (event.target as HTMLElement).closest<DBWindow>('db-window')
      if (!window) return
      window.programTitle = (event as CustomEvent<string>).detail
      this.render()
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
    const open = (kind: 'terminal' | 'repl') => () =>
      change((root, leaf) => {
        const second = { id: crypto.randomUUID().slice(0, 8), view: `${kind}/${crypto.randomUUID().slice(0, 8)}` }
        this.focused = second.id
        this.zoomed = ''
        return insert(root, leaf, second, 'down')
      })
    commands.set('terminal.new', { title: 'New terminal', run: open('terminal') })
    commands.set('repl.new', { title: 'New REPL', run: open('repl') })

    // The focused window and the window `id` exchange their places; the focus stays with the window that moved.
    const swap = (id: string | undefined) =>
      change((root, leaf) => {
        const other = leaves(root).find(other => other.id === id)
        if (other) [leaf.id, leaf.view, other.id, other.view] = [other.id, other.view, leaf.id, leaf.view]
        return root
      })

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

    // A page shown by a view, such as a plot, sends the keys pressed in it with Alt; they run the same commands.
    window.addEventListener('message', event => {
      if (event.data?.keydown) document.dispatchEvent(new KeyboardEvent('keydown', { ...event.data.keydown, cancelable: true }))
    })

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
    let carried: { id: string; x: number; y: number } | undefined
    // Where the carried window lands: the side of the window `id`, or of the screen when `id` is empty, or the place of the window `id`.
    let drop: { id: string; side: Direction } | { id: string; side: 'centre' } | undefined
    const end = () => {
      carried = drop = undefined
      this.preview.hidden = true
      this.classList.remove('dragging')
      for (const window of this.windows.values()) window.classList.remove('carried')
    }
    this.addEventListener('pointerdown', event => {
      const target = event.target as HTMLElement
      if (target.closest('button')) return
      border = this.borders[Number(target.closest<HTMLElement>('.border')?.dataset.index)]
      // A window moves only when another window is on screen beside it.
      const id = target.closest('header')?.closest<HTMLElement>('db-window')?.dataset.id
      if (id && this.root && isSplit(this.root) && !this.zoomed) carried = { id, x: event.clientX, y: event.clientY }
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
          const rest = remove(root, leaf)
          const target = id ? leaves(rest).find(other => other.id === id) : rest
          return target ? insert(rest, target, leaf, side) : root
        })
      }
      // The border moved on screen during the drag; the workspace gets the layout once, at the end.
      if (border) {
        this.layout = this.root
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

  // Put every window and border of the layout in its place, and close the windows that left the layout.
  // Store the layout in the workspace.
  // The label of what the window `leaf` shows. A terminal or a REPL without one shows the title
  // that its program sets, as shells do, or else what it is.
  label(leaf: Leaf): string {
    if (!/^(terminal|repl)\//.test(leaf.view)) return this.labels.get(leaf.view) ?? leaf.view
    return leaf.label || this.windows.get(leaf.id)?.programTitle || (leaf.view.startsWith('repl/') ? 'julia' : 'terminal')
  }

  // Read the views of the workspace, and show them.
  async list() {
    const reply = await rt.read('views')
    this.views.clear()
    this.labels.clear()
    for (const row of reply.kind === 'views' ? reply.table.toArray() : []) {
      this.views.set(row.id, { id: row.id, kind: row.kind, inputs: JSON.parse(row.inputs), outputs: JSON.parse(row.outputs), state: JSON.parse(row.state) })
      this.labels.set(row.id, row.label)
    }
    this.loaded.views = true
    this.render()
  }

  store() {
    this.written++
    this.echo = JSON.parse(JSON.stringify(this.layout))
    rt.write('layout', this.layout)
  }

  render() {
    if (!this.loaded.views || !this.loaded.layout) return
    this.root = this.layout ?? tile([...this.views.keys()])
    this.rects.clear()
    this.borders = []
    const all = this.root ? leaves(this.root) : []
    if (this.root) place(this.root, { x: 0, y: 0, w: 1, h: 1 }, this.rects, this.borders)
    if (!this.rects.has(this.focused)) this.focused = all[0]?.id ?? ''
    if (!this.rects.has(this.zoomed)) this.zoomed = ''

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
      const terminal = /^(terminal|repl)\//.test(leaf.view)
      window.show(leaf.view, terminal ? { id: leaf.view, kind: 'terminal', inputs: {}, outputs: {}, state: {} } : this.views.get(leaf.view))
      window.name(this.label(leaf))
      const { x, y, w, h } = this.zoomed === leaf.id ? { x: 0, y: 0, w: 1, h: 1 } : this.rects.get(leaf.id)!
      box(window, Math.round(x * width), Math.round(y * height), Math.round((x + w) * width) - (x + w < 1 ? 1 : 0), Math.round((y + h) * height) - (y + h < 1 ? 1 : 0))
      window.hidden = this.zoomed !== '' && this.zoomed !== leaf.id
      window.classList.toggle('focused', leaf.id === this.focused)
      window.querySelector('[data-command="window.zoom"]')!.ariaPressed = String(this.zoomed === leaf.id)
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

    // The status bar counts the views and the ones with no window, and opens the two pickers.
    const shown = new Set(all.map(leaf => leaf.view))
    const hiddenViews = [...this.views.keys()].filter(id => !shown.has(id)).length
    this.status.innerHTML =
      `<button data-command="window.open-view">${this.views.size} views${hiddenViews ? ` · ${hiddenViews} with no window` : ''}</button>` +
      `<button data-command="palette.open">Commands</button>`
    // Each button names its command and its key.
    for (const button of this.querySelectorAll<HTMLElement>('[data-command]')) {
      const name = button.dataset.command!
      button.title = [commands.get(name)?.title, keyOf(name)].filter(Boolean).join(' · ')
    }
    this.status.lastElementChild!.append(Object.assign(document.createElement('kbd'), { textContent: keyOf('palette.open') ?? '' }))
    this.status.firstElementChild!.after(this.work)

    // The focused window holds the keyboard focus, unless the picker has it.
    const window = this.windows.get(this.focused)
    if (window && !window.contains(document.activeElement) && !document.querySelector('db-picker')) window.focus()
  }
}

customElements.define('db-window', DBWindow)
customElements.define('db-tiling', DBTiling)
