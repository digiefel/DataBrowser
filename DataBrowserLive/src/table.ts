// The declaration is in Julia: kind :table, input rows, output selection, state scrollTop.
// This client draws every view of kind :table with this renderer.

import { renderer } from './renderer'

const ROW_HEIGHT = 24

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

  const cell = (text: string) => {
    const div = document.createElement('div')
    div.textContent = text
    return div
  }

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
        const names = batch.table.schema.fields.map(field => field.name)
        el.style.setProperty('--columns', String(names.length))
        header.replaceChildren(...names.map(cell))
        spacer.style.height = `${batch.totalRows * ROW_HEIGHT}px`
        rows.style.top = `${first * ROW_HEIGHT}px`
        // TODO: reuse the row elements, and format values by their Arrow type.
        rows.replaceChildren(
          ...batch.table.toArray().map((values, i) => {
            const row = document.createElement('div')
            row.className = values.id === selected ? 'row selected' : 'row'
            row.dataset.row = String(first + i)
            row.dataset.id = String(values.id)
            row.append(...names.map(name => cell(String(values[name]))))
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
