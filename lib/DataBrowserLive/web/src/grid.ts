// The display of a TableView: a table, of the rows and the columns on screen, or an array as a grid
// of its elements, of the ones on screen. The host casts any other value to a table. A user selects
// rows of a table (see rows.ts).

import './table.css'
import { display, element, type Value } from './data'
import { around } from './renderer'
import { fill, ROW_HEIGHT, WIDTH, type Column } from './table'

// Draw the rows and the columns on screen of a table of `total` rows and `count` columns, where
// `names(from, to)` gives the names of the columns from the number `from` up to `to`, and `read`
// the cells. Every column has the same width, so the columns on screen follow from the scroll position.
function grid(
  body: HTMLElement,
  { item, view }: Value,
  total: number,
  count: number,
  names: (from: number, to: number) => string[],
  read: (rows: [number, number], columns: [number, number]) => Promise<(row: number, column: number) => unknown>,
  numbers: boolean,
) {
  const header = element('div', 'header row')
  const spacer = element('div', 'spacer')
  const rows = element('div', 'rows')
  spacer.append(rows)
  body.classList.add('table') // the class of the rules in table.css
  body.replaceChildren(header, spacer)
  spacer.style.height = `${total * ROW_HEIGHT}px`
  header.style.width = rows.style.width = spacer.style.width = `${(count + 1) * WIDTH}px`
  let drawing = false
  let again = false
  let drawn: [number, number] = [0, 0] // the rows drawn, `[first, last)`
  let leftmost = 0 // the first column drawn
  let left = 0 // the horizontal scroll position drawn
  // Mark the rows that this view selects, and the cells that a subitem holds.
  const mark = () => {
    for (const [i, row] of [...rows.children].entries()) {
      row.classList.toggle('selected', view.rows.selected(body, drawn[0] + i))
      // The first cell is the number of the row, which is marked with any cell of its row.
      let any = false
      for (let column = 1; column < row.children.length; column++) {
        const on = item !== undefined && view.rows.holds(item, drawn[0] + i, leftmost + column - 1)
        row.children[column].classList.toggle('marked', on)
        any ||= on
      }
      row.firstElementChild?.classList.toggle('marked', any)
    }
  }
  if (item !== undefined) {
    view.rows.add(body, item, !numbers, mark)
    view.rows.follow(body, rows, y => Math.min(Math.max(Math.floor((y - spacer.getBoundingClientRect().top) / ROW_HEIGHT), 0), total - 1))
  }
  const draw = async () => {
    again = true
    if (drawing) return
    drawing = true
    try {
      while (again) {
        again = false
        // A hidden table, as behind a zoomed window, keeps its rows until it shows again.
        if (!body.clientHeight) break
        const [first, below] = around(body, body.scrollTop, ROW_HEIGHT)
        const last = Math.min(total, below)
        left = body.scrollLeft
        const from = Math.max(0, Math.floor(body.scrollLeft / WIDTH) - 1)
        const to = Math.min(count, from + Math.ceil(body.clientWidth / WIDTH) + 2)
        const at = await read([first, last], [from, to])
        // The first column holds the number of each row, counted from 1 as in Julia.
        const columns: Column[] = [
          { name: '', left: body.scrollLeft, width: WIDTH / 2, number: true },
          ...names(from, to).map((name, n) => ({ name, left: WIDTH / 2 + (from + n) * WIDTH, width: WIDTH, number: numbers })),
        ]
        fill(header, rows, columns, first, last - first, (row, column) => (column.name === '' ? first + row + 1 : at(row, columns.indexOf(column) - 1)))
        header.firstElementChild?.classList.add('index')
        for (const row of rows.children) row.firstElementChild?.classList.add('index')
        drawn = [first, last]
        leftmost = from
        mark()
      }
    } finally {
      drawing = false
    }
  }
  // A vertical scroll reads more rows only when the rows drawn no longer cover the screen and a screen around it.
  // The view may show the item no longer: the next list of its items then removes the table.
  const drawAgain = () => void draw().catch(() => {})
  body.onscroll = () => (body.scrollLeft !== left || around(body, body.scrollTop, ROW_HEIGHT, drawn, total) !== drawn) && drawAgain()
  new ResizeObserver(drawAgain).observe(body)
  return draw
}

display('TableView', {
  draw(body, value) {
    const { probe, read } = value
    if (probe.kind === 'table') {
      const columns = probe.columns ?? []
      return grid(body, value, probe.total, columns.length, (from, to) => columns.slice(from, to), async (rows, [from, to]) => {
        const reply = await read({ rows, columns: columns.slice(from, to) })
        if (reply.kind !== 'table') return () => undefined
        const found = columns.slice(from, to).map(name => ({ cells: reply.table.getChild(name), json: reply.table.schema.fields.find(field => field.name === name)?.metadata.has('json') }))
        return (row, column) => {
          const value = found[column]?.cells?.get(row)
          return found[column]?.json && value != null ? JSON.parse(String(value)) : value
        }
      }, false)
    }
    if (probe.kind !== 'array') return async () => {}
    // The grid shows the first two dimensions, at the first element of every other dimension.
    // TODO: choose the element of the other dimensions.
    const { size } = probe
    const rest = size.slice(2).map(() => [0, 1] as [number, number])
    return grid(body, value, size[0] ?? 0, size[1] ?? 1, (from, to) => Array.from({ length: to - from }, (_, n) => String(from + n + 1)), async (rows, columns) => {
      const reply = await read({ ranges: [rows, ...(size.length > 1 ? [columns] : []), ...rest] })
      if (reply.kind !== 'array') return () => undefined
      const height = reply.shape[0]
      const element = reply.json ? (value: unknown) => JSON.parse(String(value)) : (value: unknown) => value
      return (row, column) => element(reply.values[row + column * height])
    }, true)
  },
})
