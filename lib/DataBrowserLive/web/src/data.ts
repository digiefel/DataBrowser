// The renderer of every data view, such as a TableView or a SmartView: the data of each item of its
// input `items`, a Julia value of any type, one section for each item, with its label and the type
// of its data over the data. The host shows each value through a data view, a Julia type such as
// TableView; a SmartView picks the data view that fits each value. A *display* draws the output of
// one data view:
//
//     display         draws the output of        which is
//     TableView       a table, or an array as a grid of its elements
//     ImageView       an image that Julia shows as PNG or SVG, or an array with one pixel for each element
//     PageView        the HTML page that Julia shows, as text
//     TextView        a text, bytes or a single value
//     StructureView   the fields of a structure, each of which opens to its value
//
// `display(name, …)` adds a display for the data view with that name. The renderer reads the output
// of the view, `views/<view id>/output`, for the list of its items, and what the view shows of each
// item at the address that continues into the output by the id of the item:
//
//     views/<view id>/output             { total, items: [{ id, label }, …] }
//     views/<view id>/output/<item id>   what the display draws, read in parts, with `shown` beside each part
//
// A field of a structure continues the address by the name of the field. Each title of a SmartView
// has a button with the name of the data view, which picks another one among those that can show
// the value; the state `views` keeps the choice for the type of the value, and "Automatic" takes it
// back.

import './data.css'
import type { View } from './renderer'
import { rowSelection } from './rows'
import { pick } from './picker'
import { renderer, renderers } from './renderer'
import { at, output as outputOf, type Part, type Reply, type Workspace, type Shown } from './runtime'

// A part that holds nothing: its reply gives the kind and the size of a value.
const NOTHING: Part = { rows: [0, 0], ranges: [[0, 0]], range: [0, 0], fields: [0, 0] }

/** The output of a data view, which a display draws. */
export type Value = {
  /** The address of the output. */
  address: string
  /** The reply to a read of no part of the output. */
  probe: Reply
  /** Read a part of the output. */
  read: (part: Part) => Promise<Reply>
  /** The id of the item whose data this is, whose subitems are positions in it. A value inside the data has none. */
  item?: string
  /** The id of the item, then the names of the fields that lead to the value, which name an open field in the state `expanded`. */
  key: string[]
  view: DataView
}

/** What a display can use of the view that it draws in. */
export type DataView = {
  rows: ReturnType<typeof rowSelection>
  /** The fields that are open in the data view of the item `item`, each as its key joined by `/`, which starts with the id of its item; `setExpanded` also writes them to the state of that data view. */
  expanded: (item: string) => string[]
  setExpanded: (item: string, keys: string[]) => void
  /** Draw the entry at `address`, a field inside another value, in `body`. A call with the same `body` draws what changed. */
  inside: (body: HTMLElement, address: string, key: string[]) => Promise<unknown>
}

/** A way to draw the output of a data view. */
export type Display = {
  /** Draw the output in `body`, and return the function that draws it again after a new revision. */
  draw: (body: HTMLElement, value: Value) => () => Promise<unknown>
}

/** Every display by the name of its data view, such as `TableView`. */
export const displays = new Map<string, Display>()

/** The name of a data view without its modules: `TableView` for `DataBrowserCore.TableView`. */
export const shortName = (name: string) => name.split('.').at(-1)!

/** Add the display of the data view `name`. It also draws the windows of that view, unless its kind has a renderer already. */
export function display(name: string, added: Display) {
  displays.set(name, added)
  if (!renderers.has(name)) renderer(name, dataRenderer)
}

// The size of a value, for its title: the rows and columns of a table, or the size of an array.
function sizeOf(probe: Reply) {
  const size = probe.kind === 'table' ? [probe.total, probe.columns?.length ?? 0] : probe.kind === 'array' ? probe.size : []
  return size.length ? `  ${size.join(' × ')}` : ''
}

/** An element with a class, and with texts and other elements inside. */
export const element = (tag: string, className: string, ...children: (string | Node)[]) => {
  const made = document.createElement(tag)
  if (className) made.className = className
  made.append(...children)
  return made
}

/** Let the user choose the data view for the type of the value `shown`, in the state of a SmartView at the address `views`. */
export function pickView(ws: Workspace, views: string, shown: Shown) {
  const choices = [{ label: 'Automatic', hint: '', value: '' }, ...shown.views.map(name => ({ label: shortName(name), hint: name === shown.view ? '✓' : '', value: name }))]
  pick('Show as', choices, name => ws.write(at(views, shown.type), name ? { type: name } : null))
}

/** How a data view shows a value: also the size of the value, for its title, and whether it is a failure. */
export type Drawn = Shown & { size: string; failed: boolean }

/**
 * Draw the data view `view` in `el`, one section for each of its items. Returns the function that
 * draws the data of every item again. The output of `view` lists the items, unless `known` holds them.
 * `shows` hears how each item shows, after each read.
 */
export function dataView(el: HTMLElement, ws: Workspace, view: View, known?: { id: string; label: string }[], shows?: (shown: Drawn | undefined) => void) {
  el.classList.add('value')
  // How the data view of each item shows it, after its last read.
  const states = new Map<string, Shown>()
  // The items on screen, each with the function that draws its data again and the end of its subscription.
  let sections: { id: string; redraw: () => Promise<void>; stop: () => void }[] = []
  const window: DataView = {
    rows: rowSelection(el, ws, view),
    expanded: item => (states.get(item)?.state.expanded as string[] | undefined) ?? [],
    setExpanded: (item, keys) => {
      const shown = states.get(item)
      if (!shown) return
      // The items that share the data view share its state: in a SmartView, the items of one type.
      for (const other of states.values()) if (!view.addresses.views || other.type === shown.type) other.state = { ...other.state, expanded: keys }
      // A SmartView keeps the state of the data view that it chose for the type of the value; any
      // other data view keeps its own.
      if (view.addresses.views) ws.write(at(view.addresses.views, shown.type), shown.state)
      else if (view.addresses.expanded) ws.write(view.addresses.expanded, keys)
    },
    inside: (body, address, key) => show(body, address, key),
  }

  // Draw the value at `address` in `body`, and return how it is shown. The output is drawn anew
  // only when its data view, kind, type or size changed: a table that scrolls keeps its place when
  // another row arrives.
  const drawn = new WeakMap<HTMLElement, { signature: string; redraw: () => Promise<unknown> }>()
  const show = async (body: HTMLElement, address: string, key: string[], item?: string): Promise<Drawn | undefined> => {
    try {
      const probe = await ws.read(address, NOTHING)
      const shown = probe.shown
      const { revision: _, shown: __, ...described } = probe as Reply & Record<string, unknown>
      const signature = JSON.stringify({ ...described, view: shown?.view, type: shown?.type, table: undefined, values: undefined })
      if (drawn.get(body)?.signature !== signature) {
        const name = shortName(shown?.view ?? '')
        const found = displays.get(name)
        body.className = `value-body ${name}`
        body.onscroll = null
        window.rows.remove(body)
        if (probe.kind === 'failure') throw Object.assign(new Error(probe.message), { shown })
        if (probe.working) body.replaceChildren(element('div', 'value-note', 'Loading'))
        else if (!found) throw new Error(`This client has no display for the data view ${shown?.view}`)
        const value = { address, probe, item: shown?.itself ? item : undefined, key, view: window, read: (part: Part) => ws.read(address, part) }
        const redraw = probe.working ? async () => {} : found!.draw(body, value)
        drawn.set(body, { signature, redraw })
      }
      await drawn.get(body)!.redraw()
      return probe.working || !shown ? undefined : { ...shown, size: sizeOf(probe), failed: false }
    } catch (error) {
      drawn.delete(body)
      body.className = 'value-body failed'
      body.onscroll = null
      window.rows.remove(body)
      body.replaceChildren(element('pre', 'value-text', String((error as Error).message)))
      const { shown } = error as { shown?: Shown }
      return shown && { ...shown, size: '', failed: true }
    }
  }

  // The button of a SmartView that picks another data view for the type of the value.
  const picker = (title: HTMLElement, shown: Shown | undefined) => {
    if (!view.addresses.views) return
    const button = title.querySelector<HTMLElement>('.value-pick') ?? element('button', 'menu value-pick')
    title.append(button)
    button.hidden = !shown || !shown.views.length
    if (!shown) return
    button.textContent = `${shortName(shown.view)} ▾`
    button.onclick = () => pickView(ws, view.addresses.views, shown)
  }

  // One section for each item: its label and the type of its data, then the data. Each section
  // follows what the view shows of its item, which changes only when the item or its data view changes.
  const list = async () => {
    const output = known ? { total: known.length, items: known } : ((await outputOf(ws, view.output, {})) as { total: number; items: { id: string; label: string; item?: boolean }[] } | undefined)
    const items: { id: string; label: string; item?: boolean }[] = output?.items ?? []
    if (sections.length && items.map(item => item.id).join('\n') === sections.map(item => item.id).join('\n')) return
    for (const item of sections) item.stop()
    el.classList.toggle('alone', items.length === 1)
    const drawnSections = items.map(item => {
      const section = element('section', 'value-item')
      const title = element('header', 'value-title')
      const type = element('span', 'value-type')
      const body = element('div', 'value-body')
      // A value that the code of the view makes, such as one table of all items, has no label.
      title.append(...(item.label ? [element('span', 'value-label', item.label)] : []), type)
      section.append(title, body)
      const address = at(view.output, item.id)
      const redraw = async () => {
        const drawn = await show(body, address, [item.id], item.item === false ? undefined : item.id)
        shows?.(drawn)
        const found = drawn?.failed ? undefined : drawn
        if (found) states.set(item.id, found)
        type.textContent = found ? `${found.type}${found.size}` : ''
        picker(title, found)
      }
      const stops = [
        ws.subscribe(address, redraw),
        // The parts of the data that any view selects, such as a plot, come and go while the data stays the same. The values of variables that a code view
        // gives in `known` are no items, and neither is a value that the code of the view makes.
        ...(known || item.item === false ? [] : [ws.subscribe(at('items', item.id), () => window.rows.readSubitems(item.id))]),
      ]
      return { id: item.id, section, redraw, stop: () => stops.forEach(stop => stop()) }
    })
    sections = drawnSections
    el.replaceChildren(...drawnSections.map(item => item.section))
    if (output && output.total > items.length) el.append(element('div', 'value-note', `${output.total} items`))
    if (!items.length) el.append(element('div', 'value-note', 'No items'))
  }
  if (known) list()
  else ws.subscribe(view.output, list)
  return () => Promise.all(sections.map(item => item.redraw()))
}

function dataRenderer(el: HTMLElement, view: View, ws: Workspace) {
  dataView(el, ws, view)
}
export default renderer('data', dataRenderer)
