// The SmartView: the data of each item of its input `items`, a Julia value of any type, one section
// for each item, with its label and the type of its data over the data. For each value, the host
// chooses a data view, a Julia type such as TableView, whose output the section shows. A *display*
// draws the output of one data view:
//
//     display         draws the output of        which is
//     TableView       a table, or an array as a grid of its elements
//     ImageView       an image that Julia shows as PNG or SVG, or an array with one pixel for each element
//     PageView        the HTML page that Julia shows, as text
//     TextView        a text, bytes or a single value
//     StructureView   the fields of a structure, each of which opens to its value
//
// `display(name, …)` adds a display for the data view with that name. The SmartView reads its
// output, `view/<id>/output`, for the list of its items, and the entry of each item, which holds
// the name of the data view and its output, at the address that continues into the output:
//
//     view/data/output                       { total, items: [{ id, label }, …] }
//     view/data/output/items/<item>          { label, type, view, views, itself, output }
//     view/data/output/items/<item>/output   what the display draws, read in parts
//
// A field of a structure is an entry of its own, at the address of the output followed by the
// name of the field.

import './data.css'
import type { View } from './renderer'
import { rowSelection } from './rows'
import { at, output as outputOf, whole, type Part, type Reply, type Runtime } from './runtime'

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
  /** The fields that are open, each as its key joined by `/`; `setExpanded` also writes them to the state of the view. */
  expanded: () => string[]
  setExpanded: (keys: string[]) => void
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

/** The name of a data view without its modules: `TableView` for `DataBrowserCore.Workspace.TableView`. */
export const shortName = (name: string) => name.split('.').at(-1)!

/** Add the display of the data view `name`. */
export function display(name: string, added: Display) {
  displays.set(name, added)
}

/** An element with a class and a text. */
export const element = (tag: string, className: string, text = '') => Object.assign(document.createElement(tag), { className, textContent: text })

/** The fields of an entry, by their names: the short ones, as a read of a structure gives them. */
const fieldsOf = (reply: Reply): Record<string, unknown> =>
  reply.kind === 'structure' ? Object.fromEntries(reply.fields.map(field => [field.name, field.value])) : {}

/** An entry as `titled` sees it after each drawing: the type of the value and the name of its data view, or nothing while it loads or after a failure. */
export type Shown = { type: string; view: string; address: string } | undefined

/**
 * Draw the SmartView `view` in `el`. `titled` can change the title of an item, after each time
 * that its data was drawn. Returns the function that draws the data of every item again.
 */
export function dataView(el: HTMLElement, rt: Runtime, view: View, titled?: (title: HTMLElement, shown: Shown) => void) {
  el.classList.add('value')
  let expanded: string[] = []
  // The items on screen, each with the function that draws its data again and the end of its subscription.
  let shown: { id: string; redraw: () => Promise<void>; stop: () => void }[] = []
  const window: DataView = {
    rows: rowSelection(el, rt, view),
    expanded: () => expanded,
    setExpanded: keys => rt.write(view.state.expanded, (expanded = keys)),
    inside: (body, address, key) => show(body, address, key),
  }

  // Draw the entry at `address` in `body`, and return what it holds. The output is drawn anew only
  // when its data view, kind, type or size changed: a table that scrolls keeps its place when
  // another row arrives.
  const drawn = new WeakMap<HTMLElement, { signature: string; redraw: () => Promise<unknown> }>()
  const show = async (body: HTMLElement, address: string, key: string[], item?: string): Promise<Shown> => {
    try {
      const entry = await rt.read(address)
      const output = at(address, 'output')
      const probe = entry.working ? entry : await rt.read(output, NOTHING)
      const { type, view: name, itself } = fieldsOf(entry) as { type?: string; view?: string; itself?: boolean }
      const { revision: _, ...described } = probe as Reply & Record<string, unknown>
      const signature = JSON.stringify({ ...described, view: name, table: undefined, values: undefined })
      if (drawn.get(body)?.signature !== signature) {
        const found = displays.get(shortName(name ?? ''))
        body.className = `value-body ${shortName(name ?? '')}`
        body.onscroll = null
        window.rows.remove(body)
        if (probe.kind === 'failure') throw new Error(probe.message)
        if (probe.working) body.replaceChildren(element('div', 'value-note', 'Loading'))
        else if (!found) throw new Error(`This client has no display for the data view ${name}`)
        const redraw = probe.working ? async () => {} : found!.draw(body, { address: output, probe, item: itself ? item : undefined, key, view: window, read: part => rt.read(output, part) })
        drawn.set(body, { signature, redraw })
      }
      await drawn.get(body)!.redraw()
      return probe.working || probe.kind === 'failure' ? undefined : { type: type ?? '', view: name ?? '', address }
    } catch (error) {
      drawn.delete(body)
      body.className = 'value-body failed'
      body.onscroll = null
      window.rows.remove(body)
      body.replaceChildren(element('pre', 'value-text', String((error as Error).message)))
      return undefined
    }
  }

  // One section for each item: its label and the type of its data, then the data. Each section
  // follows the entry of its item, which changes only when the item or its data view changes.
  const list = async () => {
    const output = (await outputOf(rt, view.output, {})) as { total: number; items: { id: string; label: string }[] } | undefined
    const items = output?.items ?? []
    if (shown.length && items.map(item => item.id).join('\n') === shown.map(item => item.id).join('\n')) return
    for (const item of shown) item.stop()
    el.classList.toggle('alone', items.length === 1)
    const sections = items.map(item => {
      const section = element('section', 'value-item')
      const title = element('header', 'value-title')
      const type = element('span', 'value-type')
      const body = element('div', 'value-body')
      title.append(element('span', 'value-label', item.label), type)
      section.append(title, body)
      const address = at(view.output, 'items', item.id)
      const redraw = async () => {
        // The subitems first, so that the cells on screen show them before the data is read again.
        await window.rows.readSubitems(item.id)
        const found = await show(body, address, [item.id], item.id)
        type.textContent = found?.type ?? ''
        titled?.(title, found)
      }
      return { id: item.id, section, redraw, stop: rt.subscribe(address, redraw) }
    })
    shown = sections
    el.replaceChildren(...sections.map(item => item.section))
    if (output && output.total > items.length) el.append(element('div', 'value-note', `${output.total} items`))
    if (!items.length) el.append(element('div', 'value-note', 'No items'))
  }
  const redraw = () => Promise.all(shown.map(item => item.redraw()))

  rt.read(view.state.expanded).then(reply => {
    expanded = (whole(reply) as string[] | null) ?? []
    rt.subscribe(view.output, list)
  })
  return redraw
}
