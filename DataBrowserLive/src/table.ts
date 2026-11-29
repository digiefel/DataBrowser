// The declaration is in Julia: kind :table, input rows, output selection, and the state scrollTop,
// widths, order, hidden, sortBy and descending. This client draws every view of kind :table with
// this renderer. The host sorts the rows, so the table asks for the rows and the columns on screen alone.
// A click selects a row, with Cmd or Ctrl it adds or removes one, and with Shift it selects every
// row from the last one clicked; the Up and Down keys move the selection.

import { DataType } from 'apache-arrow'
import './table.css'
import { commands, keyOf, keys } from './commands'
import { pick } from './picker'
import { around, renderer } from './renderer'
import { whole } from './runtime'

export const ROW_HEIGHT = 24
export const WIDTH = 140 // the width of a column that nobody resized
const MIN_WIDTH = 40
const BUTTON = 24 // the room that the header keeps for its button, after the last column

// A number with at most 6 significant digits.
const digits = (x: number): string => {
  if (Number.isInteger(x) && Math.abs(x) < 1e15) return String(x)
  const size = Math.abs(x)
  return size >= 1e6 || size < 1e-4 ? x.toExponential(5).replace(/\.?0*e\+?/, 'e') : String(parseFloat(x.toPrecision(6)))
}

// A value as a cell shows it: nothing for a missing value, and the elements of a list.
const shown = (value: unknown, format = digits): string =>
  value == null ? ''
  : typeof value === 'number' ? format(value)
  : typeof value !== 'object' ? String(value)
  : Symbol.iterator in value ? [...(value as Iterable<unknown>)].map(element => shown(element, format)).join(', ')
  : JSON.stringify(value)

// The cell of `value`. The tooltip of a cell holds its whole value, with every digit of a number.
// `json` says that the value is JSON text, as in a column whose cells have several types.
export const cell = (value: unknown, json = false) => {
  const div = document.createElement('div')
  if (json && value != null) value = JSON.parse(String(value))
  const text = shown(value)
  div.title = shown(value, String)
  if (typeof value === 'number' || typeof value === 'bigint') div.className = 'number'
  // A path, alone or in a list, is cut in the middle, so that its last part stays in sight.
  const slash = typeof value === 'string' || typeof value === 'object' ? text.lastIndexOf('/', text.length - 2) : -1
  if (slash > 0) {
    div.className = 'path'
    div.append(document.createElement('span'), document.createElement('span'))
    div.children[0].textContent = text.slice(0, slash)
    div.children[1].textContent = text.slice(slash)
  } else div.textContent = text
  return div
}

/** A column of a drawn table: its name, its place in pixels, and whether its cells hold numbers or JSON text. */
export type Column = { name: string; left: number; width: number; number?: boolean; json?: boolean }

/**
 * Draw a part of a table: the names of `columns` in `header`, and in `rows` the `count` rows
 * from the row number `first`, where `at(row, column)` gives the value of a cell of the part.
 * The table view and the value view both draw their rows with it.
 */
export function fill(header: HTMLElement, rows: HTMLElement, columns: Column[], first: number, count: number, at: (row: number, column: Column) => unknown) {
  const place = (div: HTMLElement, column: Column) => {
    div.style.left = `${column.left}px`
    div.style.width = `${column.width}px`
    return div
  }
  header.replaceChildren(
    ...columns.map(column => {
      const name = place(cell(column.name), column)
      name.dataset.column = column.name
      name.classList.toggle('number', !!column.number)
      return name
    }),
  )
  rows.style.top = `${first * ROW_HEIGHT}px`
  // TODO: reuse the row elements.
  rows.replaceChildren(
    ...Array.from({ length: count }, (_, i) => {
      const row = document.createElement('div')
      row.className = 'row'
      row.dataset.row = String(first + i)
      row.append(...columns.map(column => place(cell(at(i, column), column.json), column)))
      return row
    }),
  )
}

// The command `table.columns` opens the picker of columns of the table in the focused window.
const pickers = new WeakMap<Element, () => void>()
commands.set('table.columns', {
  title: 'Show or hide columns',
  run: () => pickers.get(document.querySelector('db-window.focused .table') as Element)?.(),
})
keys.set('Alt+C', 'table.columns')

export default renderer('table', (el, rt, view) => {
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
  button.dataset.command = 'table.columns'
  button.innerHTML = '<svg viewBox="0 0 12 12" width="12" height="12" fill="none" stroke="currentColor"><path d="M2.5 2v8M6 2v8M9.5 2v8"/></svg>'
  spacer.append(rows)
  el.classList.add('table')
  el.append(header, spacer)

  let top = 0 // the scroll position to draw
  let written = 0 // the scroll position last written to the view's state
  let settling = 0 // the timer that writes the scroll position once the scroll stops
  let selected: string[] = [] // the ids of the selected rows, as the view's output holds them
  let cursor = -1 // the number of the row that the keyboard moves from
  let anchor = -1 // the number of the row where a range selection starts
  let total = 0 // the number of rows of the whole table
  let drawn: [number, number] = [0, 0] // the rows drawn, `[first, last)`
  let left = 0 // the horizontal scroll position drawn
  // The state of the view, as the workspace holds it: the width of each resized column in pixels,
  // the names of the columns in the order to show them, the names of the hidden columns, the name
  // of the column that the host sorts the rows by, and whether the largest cell comes first.
  let widths: Record<string, number> = {}
  let order: string[] = []
  let hidden: string[] = []
  let sortBy = ''
  let descending = false
  let waiting = 6 // the number of values of the state that the host has not given yet
  let names: string[] = [] // the name of every column of the input, once the host has given them
  let drawing = false
  let again = false

  // The columns that the table shows, each with its place: first the ones that the state `order`
  // names, then the others as the input gives them.
  const columns = () => {
    let left = 0
    return [...order.filter(name => names.includes(name)), ...names.filter(name => !order.includes(name))]
      .filter(name => !hidden.includes(name))
      .map(name => {
        const width = widths[name] ?? WIDTH
        left += width
        return { name, left: left - width, width }
      })
  }

  // Read the rows around the screen of the visible columns and show them. A request made during a read runs once, after it.
  const draw = async () => {
    again = true
    if (drawing || waiting || !names.length) return
    drawing = true
    try {
      while (again) {
        again = false
        // A hidden table, as behind a zoomed window, keeps its rows until it shows again.
        if (!el.clientHeight) break
        const asked = around(el, top, ROW_HEIGHT)
        const first = asked[0]
        left = el.scrollLeft
        // The columns on screen, and the ones less than WIDTH pixels to the left or right of it, which a
        // short scroll shows. Every row also carries its id, and its readiness when the input has one.
        const all = columns()
        const placed = all.filter(column => column.left + column.width > el.scrollLeft - WIDTH && column.left < el.scrollLeft + el.clientWidth + WIDTH)
        const batch = await rt.read(view.inputs.rows, {
          rows: asked,
          columns: [...new Set(['id', ...names.filter(name => name === 'readiness'), ...placed.map(column => column.name)])],
        })
        // The input holds items, or the table that a computation gave.
        if (!('table' in batch)) continue
        const fields = new Map(batch.table.schema.fields.map(field => [field.name, field]))
        const width = all.reduce((sum, column) => sum + column.width, BUTTON)
        header.style.width = rows.style.width = spacer.style.width = `${width}px`
        const values = batch.table.toArray()
        const typed = placed.map(column => {
          const type = fields.get(column.name)!.type
          return { ...column, number: DataType.isInt(type) || DataType.isFloat(type), json: fields.get(column.name)!.metadata.has('json') }
        })
        fill(header, rows, typed, first, values.length, (row, column) => values[row][column.name])
        // Each name has a grip at its right border, which changes the width of the column.
        for (const name of header.children as Iterable<HTMLElement>) {
          if (name.dataset.column === sortBy) name.ariaSort = descending ? 'descending' : 'ascending'
          name.append(Object.assign(document.createElement('i'), { className: 'grip' }))
        }
        header.append(marker, button)
        button.title = [commands.get('table.columns')?.title, keyOf('table.columns')].filter(Boolean).join(' · ')
        total = batch.total
        drawn = [first, first + values.length]
        const chosen = new Set(selected)
        spacer.style.height = `${total * ROW_HEIGHT}px`
        for (const [i, row] of ([...rows.children] as HTMLElement[]).entries()) {
          row.classList.toggle('selected', chosen.has(String(values[i].id)))
          row.classList.toggle('cursor', first + i === cursor)
          row.classList.toggle('failed', values[i].readiness === 'FAILED')
          row.dataset.id = String(values[i].id)
        }
        // The element can scroll only now that the spacer has its height.
        if (el.scrollTop !== top) el.scrollTop = top
      }
    } finally {
      drawing = false
    }
  }

  // A vertical scroll reads more rows only when the rows drawn no longer cover the screen and a screen around it.
  el.onscroll = () => {
    top = el.scrollTop
    // The view's state gets the scroll position once the scroll stops: a write at each scroll
    // event would reach the host 60 times a second, and delay its answers to the reads.
    clearTimeout(settling)
    settling = window.setTimeout(() => top !== written && rt.write(view.state.scrollTop, (written = top)), 300)
    if (el.scrollLeft !== left || around(el, top, ROW_HEIGHT, drawn, total) !== drawn) draw()
  }
  // Select the row number `row`: alone, added to or removed from the selection, or with every row
  // from the anchor. The selection holds ids, which keep their meaning when the rows change.
  // TODO(scale): a range asks the host for the id of each of its rows.
  const select = async (row: number, how: 'one' | 'toggle' | 'range' = 'one') => {
    if (row < 0 || row >= total) return
    const from = how === 'range' && anchor >= 0 ? anchor : row
    // The cursor moves at once, so that the next key starts from it.
    cursor = row
    if (how !== 'range') anchor = row
    const batch = await rt.read(view.inputs.rows, { rows: [Math.min(from, row), Math.max(from, row) + 1], columns: ['id'] })
    const found = 'table' in batch ? batch.table.toArray().map(values => String(values.id)) : []
    if (how !== 'toggle') selected = found
    else selected = selected.includes(found[0]) ? selected.filter(id => id !== found[0]) : [...selected, found[0]]
    rt.write(view.outputs.selection, selected)
    // Keep the row of the cursor on screen, under the header.
    top = Math.max(Math.min(top, row * ROW_HEIGHT), (row + 2) * ROW_HEIGHT - el.clientHeight)
    draw()
  }
  rows.onclick = event => {
    const row = (event.target as HTMLElement).closest<HTMLElement>('.row')
    if (row) select(Number(row.dataset.row), event.shiftKey ? 'range' : event.metaKey || event.ctrlKey ? 'toggle' : 'one')
  }
  // The window has the keyboard focus, so the keys arrive there.
  const parent = el.parentElement
  const pressed = (event: KeyboardEvent) => {
    if (!el.isConnected) return parent?.removeEventListener('keydown', pressed)
    if (event.altKey || event.metaKey || event.ctrlKey || (event.key !== 'ArrowDown' && event.key !== 'ArrowUp')) return
    select(Math.min(Math.max(cursor + (event.key === 'ArrowDown' ? 1 : -1), 0), total - 1), event.shiftKey ? 'range' : 'one')
    event.preventDefault()
  }
  parent?.addEventListener('keydown', pressed)

  // Dragging the grip of a column changes its width, and dragging its name moves the column to
  // where the marker shows. The workspace gets the new width or order once, at the end. A click on
  // a name sorts by its column, a second click reverses the order, and a third removes the sort.
  let drag: { name: string; x: number; width: number; grip: boolean; before?: string } | undefined
  header.onpointerdown = event => {
    const target = event.target as HTMLElement
    const name = target.closest<HTMLElement>('[data-column]')?.dataset.column
    if (!name || event.button !== 0) return
    drag = { name, x: event.clientX, width: widths[name] ?? WIDTH, grip: target.className === 'grip', before: name }
    header.setPointerCapture(event.pointerId)
  }
  header.onpointermove = event => {
    if (!drag) return
    if (drag.grip) {
      widths = { ...widths, [drag.name]: Math.max(MIN_WIDTH, Math.round(drag.width + event.clientX - drag.x)) }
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
  header.onpointerup = () => {
    if (!drag) return
    const { name, grip, before } = drag
    drag = undefined
    if (grip) return rt.write(view.state.widths, widths)
    if (marker.hidden) {
      const [by, down] = sortBy !== name ? [name, false] : descending ? ['', false] : [name, true]
      if (down !== descending) rt.write(view.state.descending, (descending = down))
      if (by !== sortBy) rt.write(view.state.sortBy, (sortBy = by))
      return draw()
    }
    marker.hidden = true
    if (before === name) return
    order = columns().map(column => column.name).filter(other => other !== name)
    order.splice(before ? order.indexOf(before) : order.length, 0, name)
    rt.write(view.state.order, order)
    draw()
  }

  // The picker lists every column, with a mark at the ones that the table shows, and hides or shows the picked one.
  pickers.set(el, () =>
    pick('Column', names.map(name => ({ label: name, hint: hidden.includes(name) ? '' : '✓', value: name })), name => {
      hidden = hidden.includes(name) ? hidden.filter(other => other !== name) : [...hidden, name]
      rt.write(view.state.hidden, hidden)
      draw()
    }),
  )
  new ResizeObserver(draw).observe(el)

  // Take each value of the state from the host, and draw once they are all here. Each of them can
  // also change in the host or in another window.
  const follow = (address: string, set: (value: any) => void) => {
    let first = true
    rt.subscribe(address, async () => {
      set(whole(await rt.read(address)))
      if (first) waiting--
      first = false
      draw()
    })
  }
  follow(view.state.widths, value => (widths = value))
  follow(view.state.order, value => (order = [...value]))
  follow(view.state.hidden, value => (hidden = [...value]))
  follow(view.state.sortBy, value => (sortBy = value))
  follow(view.state.descending, value => (descending = value))
  // The selection can also change in the host, or in another view that writes this output.
  rt.subscribe(view.outputs.selection, async () => {
    selected = ((whole(await rt.read(view.outputs.selection)) as unknown[] | null) ?? []).map(String)
    draw()
  })
  // The table starts from the scroll position kept in the state, and writes its own from then on.
  // TODO: two windows of one view should each keep their own scroll position.
  rt.read(view.state.scrollTop).then(batch => {
    top = written = Number(whole(batch) ?? 0)
    waiting--
    // A read of no rows gives the columns of the input, which can change with each revision.
    rt.subscribe(view.inputs.rows, async () => {
      const batch = await rt.read(view.inputs.rows, { rows: [0, 0] })
      names = 'table' in batch ? batch.table.schema.fields.map(field => field.name) : []
      await draw()
    })
  })
})
