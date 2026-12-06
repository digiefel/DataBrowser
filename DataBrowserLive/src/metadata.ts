// The declaration is in Julia: kind :metadata, input items, output selection, and the state
// scrollTop, widths, order, hidden and sort. This client draws every view of kind :metadata with
// this renderer: one row for each item, with its metadata in the columns. The host sorts the rows by
// the `sort` that each read gives, so the table asks for the rows and the columns on screen alone.
// A click selects a row, with Cmd or Ctrl it adds or removes one, and with Shift it selects every
// row from the last one clicked; the Up and Down keys move the selection.

import { DataType } from 'apache-arrow'
import { commands, keyOf, keys } from './commands'
import { pick } from './picker'
import { around, renderer } from './renderer'
import { whole } from './runtime'
import { fill, ROW_HEIGHT, WIDTH } from './table'

const MIN_WIDTH = 40
const BUTTON = 24 // the room that the header keeps for its button, after the last column

// The command `metadata.columns` opens the picker of columns of the table in the focused window.
const pickers = new WeakMap<Element, () => void>()
commands.set('metadata.columns', {
  title: 'Show or hide columns',
  run: () => pickers.get(document.querySelector('db-window.focused .table') as Element)?.(),
})
keys.set('Alt+C', 'metadata.columns')

export default renderer('metadata', (el, rt, view) => {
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
  // the names of the columns in the order to show them, the names of the hidden columns, and the
  // entries of its sort, each the name of a column, the name of an ordering, and `'descending'` when
  // the last value comes first.
  let widths: Record<string, number> = {}
  let order: string[] = []
  let hidden: string[] = []
  let sort: string[][] = []
  let waiting = 5 // the number of values of the state that the host has not given yet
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
        const batch = await rt.read(view.inputs.items, {
          rows: asked,
          sort,
          columns: [...new Set(['id', ...names.filter(name => name === 'readiness'), ...placed.map(column => column.name)])],
        })
        // TODO: the input can also hold another value that a computation gave, which shows nothing here.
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
          const by = sort.find(([column]) => column === name.dataset.column)
          if (by) name.ariaSort = by[2] === 'descending' ? 'descending' : 'ascending'
          name.append(Object.assign(document.createElement('i'), { className: 'grip' }))
        }
        header.append(marker, button)
        button.title = [commands.get('metadata.columns')?.title, keyOf('metadata.columns')].filter(Boolean).join(' · ')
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
    const batch = await rt.read(view.inputs.items, { rows: [Math.min(from, row), Math.max(from, row) + 1], sort, columns: ['id'] })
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
      const by = sort.find(([column]) => column === name)
      // TODO(sorting): let the person choose the ordering of a column, as the tree does.
      rt.write(view.state.sort, (sort = !by ? [[name, 'natural']] : by[2] === 'descending' ? [] : [[name, by[1], 'descending']]))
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
  follow(view.state.sort, value => (sort = value.map((entry: unknown[]) => entry.map(String))))
  // The selection can also change in the host, or in another view that shares it.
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
    rt.subscribe(view.inputs.items, async () => {
      const batch = await rt.read(view.inputs.items, { rows: [0, 0] })
      names = 'table' in batch ? batch.table.schema.fields.map(field => field.name) : []
      await draw()
    })
  })
})
