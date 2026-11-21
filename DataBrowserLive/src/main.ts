// The shell: a tiling layout that shows each view of the workspace in a window.
// TODO: commands, a command palette, and key bindings declared in the project.
// TODO: layouts and windows stored in the workspace; splitting, resizing, closing and detaching windows.

import './style.css'
import './table'
import { connect, type Runtime } from './runtime'
import { renderers, type View } from './renderer'

declare global {
  interface Window {
    DATABROWSER_HOST?: string
  }
}

// The host's address: `?host=` in a browser, the Tauri process's DATABROWSER_HOST, or the default.
const rt = connect(
  new URLSearchParams(location.search).get('host') ?? window.DATABROWSER_HOST ?? 'ws://127.0.0.1:8710/runtime',
)

/** A window: one view on screen, under a thin title bar. */
class DBWindow extends HTMLElement {
  stops: (() => void)[] = []

  show(view: View, rt: Runtime) {
    const title = document.createElement('header')
    const body = document.createElement('div')
    title.textContent = view.id
    this.tabIndex = 0
    this.append(title, body)
    // A kind without a renderer shows its name.
    const draw = renderers.get(view.kind)
    if (!draw) {
      body.textContent = view.kind
      return
    }
    // The renderer's subscriptions end when the window closes.
    const subscribe: Runtime['subscribe'] = (address, f) => {
      const stop = rt.subscribe(address, f)
      this.stops.push(stop)
      return stop
    }
    draw(body, { subscribe, scan: rt.scan, write: rt.write }, view)
  }

  // Closing a window leaves the view and its state alone.
  close() {
    for (const stop of this.stops) stop()
    this.remove()
  }
}

/** The tiling layout: the first window takes the left half, the others share the right half. */
class DBTiling extends HTMLElement {
  connectedCallback() {
    const windows = new Map<string, { declared: string; window: DBWindow }>()

    // Keep one window for each view, and make a new window when a view's declaration changes.
    rt.subscribe('views', async () => {
      const { table } = await rt.scan('views')
      const ids = new Set<string>()
      for (const row of table.toArray()) {
        const view: View = {
          id: row.id,
          kind: row.kind,
          inputs: JSON.parse(row.inputs),
          outputs: JSON.parse(row.outputs),
          state: JSON.parse(row.state),
        }
        const declared = JSON.stringify(view)
        ids.add(view.id)
        if (windows.get(view.id)?.declared === declared) continue
        // TODO: keep the place of a window whose view changed.
        windows.get(view.id)?.window.close()
        const window = document.createElement('db-window') as DBWindow
        this.append(window)
        window.show(view, rt)
        windows.set(view.id, { declared, window })
      }
      for (const [id, { window }] of windows) {
        if (ids.has(id)) continue
        window.close()
        windows.delete(id)
      }
      this.style.setProperty('--stack', String(Math.max(1, windows.size - 1)))
      if (!this.matches(':focus-within')) (this.firstElementChild as HTMLElement | null)?.focus()
    })

    // Alt with an arrow key moves the keyboard focus to the next or the previous window.
    document.addEventListener('keydown', event => {
      if (!event.altKey || !event.key.startsWith('Arrow')) return
      const all = [...this.children] as HTMLElement[]
      const step = event.key === 'ArrowDown' || event.key === 'ArrowRight' ? 1 : -1
      const focused = all.findIndex(window => window.matches(':focus-within'))
      all[(focused + step + all.length) % all.length]?.focus()
      event.preventDefault()
    })
  }
}

customElements.define('db-window', DBWindow)
customElements.define('db-tiling', DBTiling)
