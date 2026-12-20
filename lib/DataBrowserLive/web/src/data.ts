// Data views: views that show the data of each item of their input `items`, which is a Julia value
// of any type. This file draws what they share, one section for each item, with its label and the
// type of its data over the data. A *display* draws the data itself:
//
//     display     shows                                                       view
//     table       a table, or an array as a grid of its elements              TableView
//     image       an array, or a value that Julia shows as PNG or SVG         ImageView
//     page        a value that Julia shows as HTML                            PageView
//     text        a text, bytes, a single value, or what the REPL prints      TextView
//     structure   the fields of a structure, each of which opens to its value StructureView
//
// `display(kind, …)` adds a display. The views of that kind then show every value with it, and
// SmartView (smart.ts) chooses among all the displays for each value.
//
// The data of the item `id` is read through the input, with the path [id, 'data', ...].

import './data.css'
import { renderer, type View } from './renderer'
import { rowSelection } from './rows'
import { firstCount, whole, type Part, type Reply, type Runtime } from './runtime'

const ITEMS = 20 // the number of items that a view shows

// A part that holds nothing: its reply gives the kind and the size of a value.
const NOTHING: Part = { rows: [0, 0], ranges: [[0, 0]], range: [0, 0], fields: [0, 0] }

/** A value that a display draws. */
export type Value = {
  /** The names that lead to the value: `[id, 'data', ...]` for the data of an item, `[]` for the result of a computation. */
  path: string[]
  /** The reply to a read of no part of the value, after the cast that the display asked for. */
  probe: Reply
  /** Read a part of the value, after the same cast. */
  read: (part: Part) => Promise<Reply>
  /** The id of the item whose data this is, whose subitems are positions in it. A value inside the data, or cast, has none. */
  item?: string
  view: DataView
}

/** What a display can use of the view that it draws in. */
export type DataView = {
  rows: ReturnType<typeof rowSelection>
  /** The fields that are open, each as its path joined by `/`; `setExpanded` also writes them to the state of the view. */
  expanded: () => string[]
  setExpanded: (keys: string[]) => void
  /** Draw the value at `path`, inside another value, in `body`. A call with the same `body` draws what changed. */
  inside: (body: HTMLElement, path: string[]) => Promise<unknown>
}

/** A way to show a value. */
export type Display = {
  /** Whether SmartView shows a value with this display unless a person picked another one, from a read of no part of it. Of the displays that fit, the one added last is chosen. */
  fits: (probe: Reply) => boolean
  /** The kind to cast the value to first, or nothing to show it as it is. */
  as?: (probe: Reply) => string | undefined
  /** Draw the value in `body`, and return the function that draws it again after a new revision. */
  draw: (body: HTMLElement, value: Value) => () => Promise<unknown>
}

/** Every display by its kind, in the order in which they were added. */
export const displays = new Map<string, Display>()

/** The kind of the display for a value that nobody picked one for. */
export const fitting = (probe: Reply): string => [...displays].reverse().find(([, { fits }]) => fits(probe))![0]

/** Add the display of `kind`, and draw every view of that kind with it. A value inside another one shows with the display that fits it. */
export function display(kind: string, added: Display) {
  displays.set(kind, added)
  renderer(kind, (el, rt, view) => void dataView(el, rt, view, (probe, inside) => (inside ? fitting(probe) : kind)))
}

/** An element with a class and a text. */
export const element = (tag: string, className: string, text = '') => Object.assign(document.createElement(tag), { className, textContent: text })

/**
 * Draw a data view in `el`. `choose` gives the kind of the display for a value, where `inside` says
 * that it is inside another value. `titled` can change the title of an item, after each time that
 * its data was drawn. Returns the function that draws the data of every item again.
 */
export function dataView(
  el: HTMLElement,
  rt: Runtime,
  view: View,
  choose: (probe: Reply, inside: boolean) => string,
  titled?: (title: HTMLElement, probe: Reply | undefined) => void,
) {
  el.classList.add('value')
  let expanded: string[] = []
  // The items on screen, each with the function that draws its data again.
  let shown: { id: string; redraw: () => Promise<void> }[] = []
  const read = (path: string[], part: Part) => rt.read(view.inputs.items, { path, ...part })
  const window: DataView = {
    rows: rowSelection(el, rt, view),
    expanded: () => expanded,
    setExpanded: keys => rt.write(view.state.expanded, (expanded = keys)),
    inside: (body, path) => show(body, path, true),
  }

  // Draw the value at `path` in `body`, and return what a read of no part of it says. The value is
  // drawn anew only when its display, kind, type or size changed: a table that scrolls keeps its
  // place when another row arrives.
  const drawn = new WeakMap<HTMLElement, { signature: string; redraw: () => Promise<unknown> }>()
  const show = async (body: HTMLElement, path: string[], inside = false): Promise<Reply | undefined> => {
    let given: Reply | undefined
    try {
      let probe = (given = await read(path, NOTHING))
      const plain = probe.working || probe.kind === 'failure'
      const kind = plain ? '' : choose(probe, inside)
      const as = displays.get(kind)?.as?.(probe)
      if (as) probe = await read(path, { ...NOTHING, as })
      const { revision: _, ...described } = probe as Reply & Record<string, unknown>
      const signature = JSON.stringify({ ...described, display: kind, as, table: undefined, values: undefined })
      if (drawn.get(body)?.signature !== signature) {
        body.className = `value-body ${kind}`
        body.onscroll = null
        window.rows.remove(body)
        if (probe.kind === 'failure') throw new Error(probe.message)
        if (probe.working) body.replaceChildren(element('div', 'value-note', 'Loading'))
        const item = !as && path.length === 2 && path[1] === 'data' ? path[0] : undefined
        const redraw = probe.working ? async () => {} : displays.get(kind)!.draw(body, { path, probe, item, view: window, read: part => read(path, as ? { ...part, as } : part) })
        drawn.set(body, { signature, redraw })
      }
      await drawn.get(body)!.redraw()
    } catch (error) {
      drawn.delete(body)
      body.className = 'value-body failed'
      body.onscroll = null
      window.rows.remove(body)
      body.replaceChildren(element('pre', 'value-text', String((error as Error).message)))
    }
    return given
  }

  // One section for each item: its label and the type of its data, then the data.
  const list = async () => {
    const reply = await rt.read(view.inputs.items, { ...firstCount(0, ITEMS), columns: ['id', 'label'] })
    // The result of a computation that is no list of items is one value, which shows alone.
    const items = reply.kind === 'items' ? reply.table.toArray().map(row => ({ id: String(row.id), label: String(row.label), path: [String(row.id), 'data'] })) : [{ id: '', label: '', path: [] }]
    if (!shown.length || items.map(item => item.id).join('\n') !== shown.map(item => item.id).join('\n')) {
      el.classList.toggle('alone', items.length === 1)
      const sections = items.map(item => {
        const section = element('section', 'value-item')
        const title = element('header', 'value-title')
        const type = element('span', 'value-type')
        const body = element('div', 'value-body')
        title.append(element('span', 'value-label', item.label), type)
        section.append(title, body)
        const redraw = async () => {
          const probe = await show(body, item.path)
          // The type of a failure says nothing about the data.
          type.textContent = probe?.working || probe?.kind === 'failure' ? '' : (probe?.type ?? '')
          titled?.(title, probe)
        }
        return { id: item.id, section, redraw }
      })
      shown = sections
      el.replaceChildren(...sections.map(item => item.section))
      if (reply.kind === 'items' && reply.total > ITEMS) el.append(element('div', 'value-note', `${reply.total} items`))
      if (!items.length) el.append(element('div', 'value-note', 'No items'))
    }
    // The subitems first, so that the cells on screen show them before the data is read again.
    await Promise.all(shown.map(item => item.id && window.rows.readSubitems(item.id)))
    await redraw()
  }
  const redraw = () => Promise.all(shown.map(item => item.redraw()))

  if (!view.state.expanded) rt.subscribe(view.inputs.items, list)
  else
    rt.read(view.state.expanded).then(reply => {
      expanded = (whole(reply) as string[] | null) ?? []
      rt.subscribe(view.inputs.items, list)
    })
  return redraw
}
