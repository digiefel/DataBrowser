// The declaration is in Julia: kind :table, input rows, output selection, state scrollTop.
// This client draws every view of kind :table with this renderer.

import { DataType } from 'apache-arrow'
import './table.css'
import { renderer } from './renderer'

const ROW_HEIGHT = 24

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
const cell = (value: unknown, json = false) => {
  const div = document.createElement('div')
  if (json && value != null) value = JSON.parse(String(value))
  const text = shown(value)
  div.title = shown(value, String)
  if (typeof value === 'number' || typeof value === 'bigint') div.className = 'number'
  // A path is cut in the middle, so that its last part stays in sight.
  const slash = typeof value === 'string' ? value.lastIndexOf('/', value.length - 2) : -1
  if (slash > 0) {
    div.className = 'path'
    div.append(document.createElement('span'), document.createElement('span'))
    div.children[0].textContent = text.slice(0, slash)
    div.children[1].textContent = text.slice(slash)
  } else div.textContent = text
  return div
}

export default renderer('table', (el, rt, view) => {
  // The header stays on top; the spacer has the height of the whole table, and holds only the visible rows.
  // TODO: a table of several million rows is taller than a browser allows an element to be.
  const header = document.createElement('div')
  const spacer = document.createElement('div')
  const rows = document.createElement('div')
  header.className = 'header row'
  spacer.className = 'spacer'
  rows.className = 'rows'
  spacer.append(rows)
  el.classList.add('table')
  el.append(header, spacer)

  let top = 0 // the scroll position to draw
  let written = 0 // the scroll position last written to the view's state
  let selected = '' // the id of the selected row. TODO: follow view.outputs.selection, which other views and the host can also write
  let drawing = false
  let again = false

  // Scan the visible rows and show them. A request made during a scan runs once, after it.
  const draw = async () => {
    again = true
    if (drawing) return
    drawing = true
    try {
      while (again) {
        again = false
        const first = Math.floor(top / ROW_HEIGHT)
        const batch = await rt.scan(view.inputs.rows, { rows: [first, first + Math.ceil(el.clientHeight / ROW_HEIGHT) + 1] })
        // Every row carries its id, which the table shows in no column.
        // TODO: let the user show the column `id`.
        const fields = batch.table.schema.fields.filter(field => field.name !== 'id')
        el.style.setProperty('--columns', String(fields.length))
        header.replaceChildren(
          ...fields.map(field => {
            const name = cell(field.name)
            name.classList.toggle('number', DataType.isInt(field.type) || DataType.isFloat(field.type))
            return name
          }),
        )
        spacer.style.height = `${batch.totalRows * ROW_HEIGHT}px`
        rows.style.top = `${first * ROW_HEIGHT}px`
        // TODO: reuse the row elements.
        rows.replaceChildren(
          ...batch.table.toArray().map((values, i) => {
            const row = document.createElement('div')
            row.className = values.id === selected ? 'row selected' : 'row'
            row.dataset.row = String(first + i)
            row.dataset.id = String(values.id)
            row.append(...fields.map(field => cell(values[field.name], field.metadata.has('json'))))
            return row
          }),
        )
        // The element can scroll only now that the spacer has its height.
        if (el.scrollTop !== top) el.scrollTop = top
        if (top !== written) rt.write(view.state.scrollTop, (written = top))
      }
    } finally {
      drawing = false
    }
  }

  el.onscroll = () => {
    top = el.scrollTop
    draw()
  }
  // The selection holds ids, which keep their meaning when the rows change.
  rows.onclick = event => {
    const row = (event.target as HTMLElement).closest<HTMLElement>('.row')
    if (!row) return
    selected = row.dataset.id!
    rt.write(view.outputs.selection, [selected])
    draw()
  }
  new ResizeObserver(draw).observe(el)

  // Start from the scroll position kept in the view's state, when the host has one.
  // TODO: two windows of one view should each keep their own scroll position.
  rt.scan(view.state.scrollTop)
    .then(batch => (top = written = Number(batch.table.getChildAt(0)?.get(0) ?? 0)))
    .catch(() => {})
    .finally(() => rt.subscribe(view.inputs.rows, draw))
})
