// A list of lines that scrolls, as the tree and the metadata table show: it holds only the lines on
// screen, keeps the scroll position in the view's state, and selects lines with the mouse and the
// arrow keys. The renderer gives only how to read and show its lines.

import { around, type View } from './renderer'
import { whole, type Runtime } from './runtime'

/** How a click or a key changes the selection: one line alone, one line added or removed, or every line from the anchor. */
export type How = 'one' | 'toggle' | 'range'

/** Whether each tap adds or removes one line, as a click with Cmd or Ctrl does. A phone has no such keys, so a button of its windows sets it. */
export const several = { on: false }

/** The change of selection that a click with the keys of `event` makes: Shift for a range, Cmd or Ctrl to add or remove one line. */
export const howOf = (event: MouseEvent | KeyboardEvent): How => (event.shiftKey ? 'range' : event.metaKey || event.ctrlKey || several.on ? 'toggle' : 'one')

export type ListOptions = {
  /** The element that the renderer draws into. Its parent, the window, has the keyboard focus. */
  el: HTMLElement
  /** The element that scrolls, and the element inside it that has the height of every line. */
  scroller: HTMLElement
  spacer: HTMLElement
  rt: Runtime
  view: View
  /** The height of a line in pixels. */
  height: number
  /** The number of lines that a sticky header covers at the top of `scroller`. */
  header?: number
  /**
   * Read the lines `[first, last)`, counted from 0, and show them, with `selected` marked and the
   * line `cursor` as the one the keyboard moves from. Gives the number of lines of the whole list
   * and of the lines shown, or `undefined` when the host gave no reply.
   */
  show: (lines: [number, number], selected: Set<string>, cursor: number) => Promise<{ total: number; count: number } | undefined>
  /** The ids of the lines `[first, last)`, in order. */
  ids: (lines: [number, number]) => Promise<string[]>
  /** Whether the renderer has what it needs to show lines, such as the state of the view. */
  ready?: () => boolean
  /** Whether a scroll needs the lines read again for another reason than a vertical move, such as a horizontal one. */
  moved?: () => boolean
  /** The keys of the renderer besides Up and Down. Returns `true` when it took the key. */
  keydown?: (event: KeyboardEvent) => boolean
  /** Called with each new revision of the view's output, once the scroll position is known. Draws the list by default. */
  changed?: () => unknown
}

export type List = {
  /** Read the lines around the screen and show them. A request made during a read runs once, after it. */
  draw: () => Promise<void>
  /** Select the line `line`, and keep it on screen. */
  select: (line: number, how?: How) => Promise<void>
  /** Make `ids` the selection, as the view's output holds it. */
  choose: (ids: string[]) => void
  /** The line that the keyboard moves from, or -1. */
  readonly cursor: number
  /** The number of lines of the whole list. */
  readonly total: number
}

/**
 * Make a scrolled list in `options.scroller`. The list starts from the scroll position kept in the
 * state `range` of the view, writes its own once a scroll stops, and follows the output `selection`,
 * which can also change in the host or in another view that shares it.
 */
export function scrolledList(options: ListOptions): List {
  const { el, scroller, spacer, rt, view, height, header = 0 } = options
  let top = 0 // the scroll position to draw
  let written = 0 // the first line on screen last written to the view's state, counted from 0
  let settling = 0 // the timer that writes the scroll position once the scroll stops
  let selected: string[] = [] // the ids of the selected lines, as the view's output holds them
  let cursor = -1
  let anchor = -1 // the line where a range selection starts
  let total = 0
  let drawn: [number, number] = [0, 0] // the lines shown, `[first, last)`
  let started = false // whether the scroll position kept in the state is known
  let drawing = false
  let again = false
  let choosing: Promise<void> = Promise.resolve() // the last selection by a click or a key

  const draw = async () => {
    again = true
    if (drawing || !started || !(options.ready?.() ?? true)) return
    drawing = true
    try {
      while (again) {
        again = false
        // A hidden list, as behind a zoomed window, keeps its lines until it shows again.
        if (!scroller.clientHeight) break
        const asked = around(scroller, top, height)
        const shown = await options.show(asked, new Set(selected), cursor)
        if (!shown) continue
        total = shown.total
        drawn = [asked[0], asked[0] + shown.count]
        spacer.style.height = `${total * height}px`
        // The element can scroll only now that the spacer has its height.
        if (scroller.scrollTop !== top) scroller.scrollTop = top
      }
    } finally {
      drawing = false
    }
  }

  const choose = (ids: string[]) => {
    selected = ids
    rt.write(view.outputs.selection, selected)
    draw()
  }

  // The selection holds ids, which keep their meaning when the lines change.
  // TODO(scale): a range asks the host for the id of each of its lines.
  const select = async (line: number, how: How = 'one') => {
    if (line < 0 || line >= total) return
    const from = how === 'range' && anchor >= 0 ? anchor : line
    // The cursor moves at once, so that the next key starts from it.
    cursor = line
    if (how !== 'range') anchor = line
    const asked = options.ids([Math.min(from, line), Math.max(from, line) + 1])
    // The host can answer a later read first, so each selection waits for the one before it: the
    // last click or key gives the last selection.
    choosing = Promise.allSettled([asked, choosing]).then(async () => {
      const found = await asked
      // Keep the line of the cursor on screen, below the header.
      top = Math.max(Math.min(top, line * height), (line + 1 + header) * height - scroller.clientHeight)
      if (how !== 'toggle') return choose(found)
      choose(selected.includes(found[0]) ? selected.filter(id => id !== found[0]) : [...selected, found[0]])
    })
    return choosing
  }

  // A scroll reads more lines only when the lines shown no longer cover the screen and a screen around it.
  scroller.addEventListener('scroll', () => {
    top = scroller.scrollTop
    // The view's state gets the scroll position once the scroll stops: a write at each scroll
    // event would reach the host 60 times a second, and delay its answers to the reads.
    clearTimeout(settling)
    settling = window.setTimeout(() => {
      const line = Math.floor(top / height)
      if (line !== written) rt.write(view.state.range, [(written = line), line + Math.ceil(scroller.clientHeight / height)])
    }, 300)
    if (options.moved?.() || around(scroller, top, height, drawn, total) !== drawn) draw()
  })

  // The window has the keyboard focus, so the keys arrive there.
  const parent = el.parentElement
  const pressed = (event: KeyboardEvent) => {
    if (!el.isConnected) return parent?.removeEventListener('keydown', pressed)
    // A text field takes its own keys.
    if ((event.target as HTMLElement).closest('input')) return
    if (options.keydown?.(event)) return event.preventDefault()
    if (event.altKey || event.metaKey || event.ctrlKey || (event.key !== 'ArrowDown' && event.key !== 'ArrowUp')) return
    select(Math.min(Math.max(cursor + (event.key === 'ArrowDown' ? 1 : -1), 0), total - 1), event.shiftKey ? 'range' : 'one')
    event.preventDefault()
  }
  parent?.addEventListener('keydown', pressed)
  new ResizeObserver(draw).observe(scroller)

  rt.subscribe(view.outputs.selection, async () => {
    selected = ((whole(await rt.read(view.outputs.selection)) as unknown[] | null) ?? []).map(String)
    draw()
  })
  // TODO: two windows of one view should each keep their own scroll position.
  // The state holds the positions of the items on screen, counted from 1.
  rt.read(view.state.range)
    .then(batch => (top = (written = Number((whole(batch) as ArrayLike<number> | null)?.[0] ?? 1) - 1) * height))
    .catch(() => {})
    .finally(() => {
      started = true
      rt.subscribe(view.output, options.changed ?? draw)
    })

  return {
    draw,
    select,
    choose,
    get cursor() {
      return cursor
    },
    get total() {
      return total
    },
  }
}
