// The renderers of this client: one function for each kind of view it can draw.

import type { Runtime } from './runtime'

/**
 * A view as the workspace declares it. The declaration is in the project; `inputs`, `outputs` and
 * `addresses` map each input, output and state to its address, for example `view.inputs.items`, and `output` is the
 * address of what the view shows. `follows` maps
 * each input that follows a value to the id of the selection or the item that it follows, or to the
 * address of another value, such as the output of a view, and `selects` maps
 * each output that holds a selection to its id and to what it holds: items, or parts of their data.
 */
export type DeclaredView = {
  id: string
  kind: string
  output: string
  inputs: Record<string, string>
  outputs: Record<string, string>
  addresses: Record<string, string>
  follows: Record<string, string>
  selects: Record<string, { id: string; of: 'items' | 'parts' }>
  /** Whether the view takes the messages `Run`, `Start` and `Stop`, and so has the address `view/<id>/run`, which says when it runs. */
  runs?: boolean
}

/** A view as its renderer sees it, with the values of its states, which `state.ts` keeps in step with every other window. */
export type View = DeclaredView & {
  /** The value of each state that the renderer follows or has written, and of its selection, `selection`. */
  state: Record<string, any>
  /**
   * Give states or the selection new values, such as `view.write({ sort: 'label' })`: here at once, and in the workspace. For a view in the code, whose states
   * are in a file, `{ trial: true }` leaves the file as it is, as while the mouse is over a choice.
   */
  write(values: Record<string, unknown>, options?: { trial?: boolean }): void
  /**
   * Follow the states `names`: call `f` once `view.state` has all of them, and again after each change of one,
   * whether this window, another window or a script made it.
   */
  follow(names: string[], f: () => unknown): void
}

/**
 * Draws one view into `el`, and reaches the workspace only through `rt`. It may return a function,
 * which the window calls when it draws the view again or closes, after it ended the subscriptions of `rt`.
 */
export type Renderer = (el: HTMLElement, rt: Runtime, view: View) => unknown

/**
 * The lines that a view which scrolls `el` to `top` pixels, with lines `height` pixels high,
 * draws: the lines on screen and two screens above and below them, as `[first, last)`. The scroll
 * then shows lines already drawn while the host reads the next ones, since a fast scroll moves a
 * screen in a few frames. Given the lines drawn now, `drawn`, and the number of all lines, `total`,
 * it returns `drawn` itself while they still cover the screen and one screen above and below it.
 */
export function around(el: HTMLElement, top: number, height: number, drawn?: [number, number], total = Infinity): [number, number] {
  const first = Math.floor(top / height)
  const screen = Math.ceil(el.clientHeight / height) + 1
  if (drawn && drawn[0] <= Math.max(0, first - screen) && drawn[1] >= Math.min(total, first + 2 * screen)) return drawn
  return [Math.max(0, first - 2 * screen), first + 3 * screen]
}

/** The renderer of each kind of view. */
export const renderers = new Map<string, Renderer>()

/** Draw every view of `kind` with `draw`. */
export function renderer(kind: string, draw: Renderer): Renderer {
  renderers.set(kind, draw)
  return draw
}
