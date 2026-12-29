// The declaration is in Julia: `MetadataTable`. This client draws every view of kind :metadata with
// this renderer: one row for each item, with its metadata in the columns. The host sorts the items, so the
// table reads the items and the columns on screen alone.
// A click selects a row, with Cmd or Ctrl it adds or removes one, and with Shift it selects every
// row from the last one clicked; the Up and Down keys move the selection.

import { DataType, type Field } from 'apache-arrow'
import { commands, keyOf } from './commands'
import { pick } from './picker'
import { howOf, scrolledList } from './list'
import { renderer } from './renderer'
import { output, whole } from './runtime'
import { phone } from './phone'
import { fill, ROW_HEIGHT, shown, WIDTH } from './table'

const MIN_WIDTH = 40
// A phone has columns as wide as their contents, up to this width in pixels, and up to half of the screen for the first one.
const MAX_FITTED = 260
// The widths that a finger gave to columns on a phone, by the id of the view and the name of the column. They stay apart
// from the state `widths`, which holds those of larger screens.
const PHONE_WIDTHS = 'clients/DataBrowserLivePhone/widths'
const PADDING = 18 // the space beside the text of a cell, and one pixel for the line and one for rounding
const BUTTON = 24 // the room that the header keeps for its button, after the last column

// The command `metadata.columns` opens the picker of columns of the table in the focused window.
const pickers = new WeakMap<Element, () => void>()
commands.set('metadata.columns', {
  title: 'Show or hide columns',
  run: () => pickers.get(document.querySelector('db-window.focused .table') as Element)?.(),
})

export default renderer('metadata', (el, view, ws) => {
  // The header stays on top; the spacer has the height of the whole table, and holds only the visible rows.
  // TODO: a table of several million rows is taller than a browser allows an element to be.
  const header = document.createElement('div')
  const spacer = document.createElement('div')
  const rows = document.createElement('div')
  const marker = document.createElement('i')
  const button = document.createElement('button')
  header.className = 'header row'
  spacer.className = 'spacer'
  rows.className = 'rows'
  marker.className = 'marker'
  marker.hidden = true
  button.dataset.command = 'metadata.columns'
  button.innerHTML = '<svg viewBox="0 0 12 12" width="12" height="12" fill="none" stroke="currentColor"><path d="M2.5 2v8M6 2v8M9.5 2v8"/></svg>'
  spacer.append(rows)
  el.classList.add('table')
  el.append(header, spacer)

  let left = 0 // the horizontal scroll position drawn
  // The states of the view that the table follows: the width of each resized column in pixels, the
  // names of the columns in the order to show them, the names of the hidden columns, and its sort, the
  // text of a SQL ORDER BY, such as `"pulse" DESC`. If `columns` has names, the table has these columns alone.
  const state = view.state as { columns: string[]; widths: Record<string, number>; order: string[]; hidden: string[]; sort: string }
  let resized: Record<string, number> = {} // the width of a column while its border is dragged
  // On a phone: the width that fits the contents of a column, once the table has read some, and those that a finger gave.
  const fitted: Record<string, number> = {}
  let chosenWidths: Record<string, Record<string, number>> = {}
  const widthOf = (name: string) => (phone ? chosenWidths[view.id]?.[name] ?? fitted[name] : state.widths[name]) ?? WIDTH
  // The width in pixels of the longest of `lines` in the cells of the table.
  const lengthOf = (lines: string[]) => {
    const probe = document.createElement('div')
    probe.style.cssText = 'position: absolute; visibility: hidden; white-space: pre; font-weight: 500; font-variant-numeric: tabular-nums'
    probe.textContent = lines.join('\n')
    el.append(probe)
    const length = Math.ceil(probe.getBoundingClientRect().width)
    probe.remove()
    return length
  }
  // The ORDER BY of one column, ascending or descending.
  const sortBy = (name: string, down: boolean) => `"${name.replaceAll('"', '""')}"${down ? ' DESC' : ''}`
  let ready = false // whether the host has given the states
  let given: string[] = [] // the name of every column of the input, once the host has given them
  let names: string[] = [] // the columns that the table can show

  // The columns that the table shows, each with its place: first the ones that the state `order`
  // names, then the others as the input gives them.
  const columns = () => {
    let left = 0
    return [...state.order.filter(name => names.includes(name)), ...names.filter(name => !state.order.includes(name))]
      .filter(name => !state.hidden.includes(name))
      .map(name => {
        const width = resized[name] ?? widthOf(name)
        left += width
        return { name, left: left - width, width }
      })
  }

  // Read the rows `asked` of the visible columns and show them.
  const show = async (asked: [number, number], chosen: Set<string>, cursor: number): Promise<{ total: number; count: number } | undefined> => {
    const first = asked[0]
    left = el.scrollLeft
    // The columns on screen, and the ones less than WIDTH pixels to the left or right of it, which a
    // short scroll shows. Every row also carries its id, and its readiness when the input has one.
    const all = columns()
    const placed = all.filter((column, i) => (phone && i === 0) || column.left + column.width > el.scrollLeft - WIDTH && column.left < el.scrollLeft + el.clientWidth + WIDTH)
    const found = await output(ws, view.output, {
      range: asked,
      columns: [...new Set(['id', ...given.filter(name => name === 'readiness'), ...placed.map(column => column.name)])],
    })
    if (!found) return undefined
    const fields = new Map<string, Field>(found.cells.schema.fields.map((field: Field) => [field.name, field]))
    const width = all.reduce((sum, column) => sum + column.width, BUTTON)
    header.style.width = rows.style.width = spacer.style.width = `${width}px`
    const values = found.cells.toArray()
    // The first rows that the table reads give the width of each column, which then stays, so that nothing moves in a
    // scroll. Narrower columns leave room for more of them, so the table reads again.
    const unfitted = phone && values.length ? placed.filter(column => !(column.name in fitted)) : []
    for (const { name } of unfitted) {
      const json = fields.get(name)!.metadata.has('json')
      const texts = values.map((row: any) => shown(json && row[name] != null ? JSON.parse(String(row[name])) : row[name]))
      const length = lengthOf([`↓ ${name}`, ...texts]) + PADDING
      fitted[name] = Math.max(MIN_WIDTH, Math.min(length, name === all[0].name ? Math.floor(el.clientWidth / 2) : MAX_FITTED))
    }
    if (unfitted.length) return show(asked, chosen, cursor)
    const typed = placed.map(column => {
      const type = fields.get(column.name)!.type
      return { ...column, number: DataType.isInt(type) || DataType.isFloat(type), json: fields.get(column.name)!.metadata.has('json') }
    })
    fill(header, rows, typed, first, values.length, (row, column) => values[row][column.name])
    // Each name has a grip at its right border, which changes the width of the column.
    for (const name of header.children as Iterable<HTMLElement>) {
      const column = name.dataset.column ?? ''
      if (state.sort === sortBy(column, false)) name.ariaSort = 'ascending'
      if (state.sort === sortBy(column, true)) name.ariaSort = 'descending'
      name.append(Object.assign(document.createElement('i'), { className: 'grip' }))
    }
    if (phone) for (const row of [header, ...rows.children]) row.firstElementChild?.classList.add('pinned')
    header.append(marker, button)
    button.title = [commands.get('metadata.columns')?.title, keyOf('metadata.columns')].filter(Boolean).join(' · ')
    for (const [i, row] of ([...rows.children] as HTMLElement[]).entries()) {
      row.classList.toggle('selected', chosen.has(String(values[i].id)))
      row.classList.toggle('cursor', first + i === cursor)
      row.classList.toggle('failed', values[i].readiness === 'FAILED')
      row.dataset.id = String(values[i].id)
    }
    return { total: found.total, count: values.length }
  }

  // The list scrolls the rows and selects them; a horizontal scroll reads the newly visible columns.
  const list = scrolledList({
    el,
    scroller: el,
    spacer,
    ws,
    view,
    height: ROW_HEIGHT,
    header: 1,
    show,
    ids: async lines => {
      const range = await output(ws, view.output, { range: lines, columns: ['id'] })
      return range ? range.cells.toArray().map((values: any) => String(values.id)) : []
    },
    ready: () => ready && names.length > 0,
    moved: () => el.scrollLeft !== left,
    // A read of no items gives the names of the columns, which can change with each revision.
    changed: async () => {
      given = (await output(ws, view.output, { range: [0, 0] }))?.names ?? []
      choose()
      await draw()
    },
  })
  const draw = list.draw
  const choose = () => (names = state.columns?.length ? state.columns.filter(name => given.includes(name)) : given)
  rows.onclick = event => {
    const row = (event.target as HTMLElement).closest<HTMLElement>('.row')
    if (row) list.select(Number(row.dataset.row), howOf(event))
  }

  // Dragging the grip of a column changes its width, and dragging its name moves the column to
  // where the marker shows. The workspace gets the new width or order once, at the end. A click on
  // a name sorts by its column, a second click reverses the order, and a third removes the sort.
  let drag: { name: string; x: number; width: number; grip: boolean; before?: string } | undefined
  header.onpointerdown = event => {
    const target = event.target as HTMLElement
    const name = target.closest<HTMLElement>('[data-column]')?.dataset.column
    if (!name || event.button !== 0) return
    drag = { name, x: event.clientX, width: widthOf(name), grip: target.className === 'grip', before: name }
    header.setPointerCapture(event.pointerId)
  }
  header.onpointermove = event => {
    if (!drag) return
    if (drag.grip) {
      resized = { [drag.name]: Math.max(MIN_WIDTH, Math.round(drag.width + event.clientX - drag.x)) }
      draw()
    } else if (!marker.hidden || Math.abs(event.clientX - drag.x) > 4) {
      // The column goes before the first column whose middle is right of the pointer, or last.
      const placed = columns()
      const x = event.clientX - header.getBoundingClientRect().left
      const next = placed.find(column => x < column.left + column.width / 2)
      const last = placed[placed.length - 1]
      drag.before = next?.name
      marker.style.left = `${next ? next.left : last.left + last.width}px`
      marker.hidden = false
    }
  }
  // A finger that scrolls the table, instead of dragging a column.
  header.onpointercancel = () => {
    drag = undefined
    resized = {}
    marker.hidden = true
  }
  header.onpointerup = () => {
    if (!drag) return
    const { name, grip, before } = drag
    drag = undefined
    if (grip && phone) {
      chosenWidths = { ...chosenWidths, [view.id]: { ...chosenWidths[view.id], ...resized } }
      resized = {}
      return ws.write(PHONE_WIDTHS, chosenWidths)
    }
    if (grip) {
      const widths = { ...state.widths, ...resized }
      resized = {}
      return view.write({ widths })
    }
    if (marker.hidden) {
      return view.write({ sort: state.sort === sortBy(name, false) ? sortBy(name, true) : state.sort === sortBy(name, true) ? '' : sortBy(name, false) })
    }
    marker.hidden = true
    if (before === name) return
    const order = columns().map(column => column.name).filter(other => other !== name)
    order.splice(before ? order.indexOf(before) : order.length, 0, name)
    view.write({ order })
  }

  // The picker lists every column, with a mark at the ones that the table shows, and hides or shows the picked one.
  pickers.set(el, () =>
    pick('Column', names.map(name => ({ label: name, hint: state.hidden.includes(name) ? '' : '✓', value: name })), name => {
      view.write({ hidden: state.hidden.includes(name) ? state.hidden.filter(other => other !== name) : [...state.hidden, name] })
    }),
  )

  if (phone) ws.subscribe(PHONE_WIDTHS, async () => {
    chosenWidths = JSON.parse(whole(await ws.read(PHONE_WIDTHS)) ?? '{}')
    draw()
  })
  view.follow(['columns', 'widths', 'order', 'hidden', 'sort'], () => {
    ready = true
    choose()
    draw()
  })
}, { widths: {}, order: [], hidden: ['id', 'readiness'] })
