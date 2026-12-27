// What every table draws with: its cells, its header and its rows.

import './table.css'
import { ROW_HEIGHT } from './phone'

export { ROW_HEIGHT }
export const WIDTH = 140 // the width of a column that nobody resized

// A number with at most 6 significant digits.
const digits = (x: number): string => {
  if (Number.isInteger(x) && Math.abs(x) < 1e15) return String(x)
  const size = Math.abs(x)
  return size >= 1e6 || size < 1e-4 ? x.toExponential(5).replace(/\.?0*e\+?/, 'e') : String(parseFloat(x.toPrecision(6)))
}

// A value as a cell shows it: nothing for a missing value, and the elements of a list.
export const shown = (value: unknown, format = digits): string =>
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
 * The metadata table and the display `table` both draw their rows with it.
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
