// The rows that a person selects in the tables of a data view, and the cells that subitems hold.
//
// In the table of an item, a click selects a row, a drag selects the rows that it crosses, a
// click with Shift every row from the last one clicked, and a click with Cmd or Ctrl adds rows to
// the selection or removes one. Cmd-A selects every row of every table, and Escape or a click
// beside the rows clears the selection. While the mouse drags, only this window marks the rows;
// at the release, the view writes the selection to its output once. The workspace makes it a
// subitem of the item. A view without an output `selection` selects no rows.
//
// The address item/<id>/subitems gives every subitem of an item, also one that a script made, with
// its positions in each dimension as ranges. The view reads it each time it draws the item, and
// tints the cells on screen that a subitem holds, in a table or a grid.
// TODO: select elements of an array, a rectangle of an image, characters of a text and fields of a structure.

import type { View } from './renderer'
import { at, whole, type Runtime, type Span } from './runtime'

// Whether one of `spans`, sorted ranges that do not overlap, holds the position `at`.
const within = (spans: Span[], at: number) => {
  // The last range that starts at or before `at`.
  let low = 0
  let high = spans.length
  while (low < high) {
    const middle = (low + high) >> 1
    if (spans[middle][0] <= at) low = middle + 1
    else high = middle
  }
  const span = spans[low - 1]
  return span !== undefined && at < span[1] && (at - span[0]) % (span[2] ?? 1) === 0
}

/** The selected rows of the data view `view`, which draws in `el`. */
export function rowSelection(el: HTMLElement, rt: Runtime, view: View) {
  const output = view.outputs.selection as string | undefined
  // The rows that this view selects in the table of each item, counted from 0, or 'all', as its
  // output `selection` holds them. While the mouse drags across the rows of a table, `dragging`
  // holds the rows from where it started to where it is, which this window marks until the
  // release; with `adding`, the rows join the selection, and otherwise they replace it.
  let chosen = new Map<string, Set<number> | 'all'>()
  let dragging: { id: string; from: number; to: number; adding: boolean } | undefined
  let anchor: { id: string; row: number } | undefined // the row where a selection with Shift starts
  // Each table or grid on screen, by its element: the item whose data it shows, whether a person
  // selects its rows, and the function that marks its rows and cells again.
  const grids = new Map<HTMLElement, { id: string; selectable: boolean; mark: () => void }>()
  // For each item on screen, whether a subitem holds the cell at a row and a column, counted from 0.
  const held = new Map<string, (row: number, column: number) => boolean>()

  const markAll = () => {
    for (const [body, grid] of grids) body.isConnected ? grid.mark() : grids.delete(body)
  }
  // Write the selection to the output: for each item, the rows counted from 1, as in Julia, and every column.
  // TODO(scale): a range of rows is written as the list of its rows.
  const commit = () => {
    if (output) rt.write(output, Object.fromEntries([...chosen].map(([id, rows]) => [id, [rows === 'all' ? ':' : [...rows].sort((a, b) => a - b).map(row => row + 1), ':']])))
    markAll()
  }

  if (output) {
    // A press beside the rows of a table clears the selection; a press on a button or on a scroll bar keeps it.
    el.addEventListener('pointerdown', event => {
      const target = event.target as HTMLElement
      if (!chosen.size || target.closest('.rows, button') || event.offsetX > target.clientWidth || event.offsetY > target.clientHeight) return
      chosen = new Map()
      commit()
    })
    // The window has the keyboard focus, so the keys arrive there.
    const parent = el.parentElement
    const pressed = (event: KeyboardEvent) => {
      if (!el.isConnected) return parent?.removeEventListener('keydown', pressed)
      if (document.querySelector('db-picker')) return
      if (event.key === 'Escape' && chosen.size) {
        chosen = new Map()
        commit()
      } else if ((event.metaKey || event.ctrlKey) && !event.altKey && event.code === 'KeyA') {
        event.preventDefault()
        const ids = [...new Set([...grids].filter(([body, grid]) => body.isConnected && grid.selectable).map(([, grid]) => grid.id))]
        if (!ids.length) return
        chosen = new Map(ids.map(id => [id, 'all']))
        commit()
      }
    }
    parent?.addEventListener('keydown', pressed)
    // The selection can also change in the host, or in another window of the view. The output holds,
    // for each item, the rows and then the columns.
    rt.subscribe(output, async () => {
      const reply = await rt.read(output)
      const next = new Map<string, Set<number> | 'all'>()
      if (reply.kind === 'structure')
        for (const { name } of reply.fields) {
          // An item that left the selection meanwhile has no rows; the next revision lists the others.
          const rows = (await rt.read(at(output, name)).then(whole, () => null))?.[0]
          if (rows === ':') next.set(name, 'all')
          else if (Array.isArray(rows)) next.set(name, new Set(rows.map(row => Number(row) - 1)))
        }
      chosen = next
      markAll()
    })
  }

  return {
    /** Mark the table or the grid in `body`, which shows the data of the item `id`, with `mark` after each change. */
    add: (body: HTMLElement, id: string, selectable: boolean, mark: () => void) => {
      grids.set(body, { id, selectable: selectable && !!output, mark })
    },
    remove: (body: HTMLElement) => {
      grids.delete(body)
    },

    /** Whether this view selects the row `row` of the table in `body`, or the drag crosses it. */
    selected: (body: HTMLElement, row: number): boolean => {
      const grid = grids.get(body)
      if (!grid?.selectable) return false
      if (dragging?.id === grid.id && row >= Math.min(dragging.from, dragging.to) && row <= Math.max(dragging.from, dragging.to)) return true
      if (dragging && !dragging.adding) return false
      const rows = chosen.get(grid.id)
      return rows === 'all' || !!rows?.has(row)
    },

    /** Whether a subitem of the item `id` holds the cell at `row` and `column`. */
    holds: (id: string, row: number, column: number): boolean => held.get(id)?.(row, column) ?? false,

    /** Read the subitems of the item `id`, and mark the cells that they hold: a cell at a row and a column, and at the first element of every other dimension. */
    readSubitems: async (id: string) => {
      const reply = await rt.read(at('item', id, 'subitems')).catch(() => undefined)
      if (reply?.kind !== 'subitems' || !reply.subitems.length) held.delete(id)
      else {
        const { subitems } = reply
        held.set(id, (row, column) => subitems.some(({ indices }) => indices.every((spans, d) => within(spans, d === 0 ? row : d === 1 ? column : 0))))
      }
      markAll()
    },

    /** Let a person select rows in `rows`, the rows of the table in `body`. `rowAt(y)` gives the row at a height of the page, also above or below the rows drawn. */
    follow: (body: HTMLElement, rows: HTMLElement, rowAt: (y: number) => number) => {
      const grid = grids.get(body)
      if (!grid?.selectable) return
      const { id } = grid
      body.classList.add('selectable')
      rows.onpointerdown = event => {
        if (event.button !== 0 || !rows.children.length) return
        const row = rowAt(event.clientY)
        const before = chosen.get(id)
        // A click with Cmd or Ctrl on a selected row removes it.
        // TODO: remove a row from a table whose every row is selected.
        if ((event.metaKey || event.ctrlKey) && before instanceof Set && before.has(row)) {
          before.delete(row)
          if (!before.size) chosen.delete(id)
          return commit()
        }
        const from = event.shiftKey && anchor?.id === id ? anchor.row : row
        if (!event.shiftKey) anchor = { id, row }
        dragging = { id, from, to: row, adding: event.metaKey || event.ctrlKey }
        rows.setPointerCapture(event.pointerId)
        markAll()
      }
      // TODO: scroll the table while the mouse drags beyond its top or bottom.
      rows.onpointermove = event => {
        if (dragging?.id !== id) return
        const row = rowAt(event.clientY)
        if (row !== dragging.to) (dragging.to = row), markAll()
      }
      rows.onpointerup = () => {
        if (dragging?.id !== id) return
        const { from, to, adding } = dragging
        dragging = undefined
        if (!adding) chosen = new Map()
        const before = chosen.get(id)
        const crossed = Array.from({ length: Math.abs(to - from) + 1 }, (_, n) => Math.min(from, to) + n)
        if (before !== 'all') chosen.set(id, new Set([...(before ?? []), ...crossed]))
        commit()
      }
      rows.onpointercancel = () => ((dragging = undefined), markAll())
    },
  }
}
