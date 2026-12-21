// The renderers of this client: one function for each kind of view it can draw.

import type { Runtime } from './runtime'

/**
 * A view as its renderer sees it. The declaration is in the project; `inputs`, `outputs` and
 * `state` map each declared field to its address, for example `view.inputs.items`, and `output` is the
 * address of what the view shows. `follows` maps
 * each input that follows a value to the id of the selection or the item that it follows, or to the
 * address of another value, such as the output of a view, and `selects` maps
 * each output that holds a selection to its id and to what it holds: items, or parts of their data.
 */
export type View = {
  id: string
  kind: string
  output: string
  inputs: Record<string, string>
  outputs: Record<string, string>
  state: Record<string, string>
  follows: Record<string, string>
  selects: Record<string, { id: string; of: 'items' | 'parts' }>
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
