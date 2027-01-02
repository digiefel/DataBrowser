// The renderers of this client: one function for each kind of view it can draw.

import type { Workspace } from './runtime'

/**
 * A view as the workspace declares it. `inputs` and
 * `addresses` map each input and each state to its address, for example `view.inputs.items`, and `output` is the
 * address of what the view shows. The selection is the state `selection`. `follows` maps
 * each input with one address to the id of the selection there, or to the
 * address of another value, such as the output of a view, and `selects` gives the id of the selection, which several views can share, and
 * what it holds: items of the whole workspace, as in a tree, or parts of their data.
 */
export type DeclaredView = {
  id: string
  kind: string
  output: string
  inputs: Record<string, string>
  addresses: Record<string, string>
  follows: Record<string, string>
  selects: { id: string; of: 'items' | 'parts' }
  /** Whether the view takes the messages `Run`, `Start` and `Stop`, and so has the address `views/<view id>/run`, which says when it runs. */
  runs?: boolean
}

/** A view as its renderer sees it, with the values of its states, which `state.ts` keeps in step with every other window. */
export type View = DeclaredView & {
  /** The value of each state that the renderer follows or has written, such as `selection`, what the user picked. For a mod, of every state. */
  state: Record<string, any>
  /**
   * Give states new values, such as `view.write({ sort: 'label' })`: here at once, and in the workspace. For a view in the code, whose states
   * are in a file, `{ trial: true }` leaves the file as it is, as while the mouse is over a choice.
   */
  write(values: Record<string, unknown>, options?: { trial?: boolean }): void
  /**
   * Follow a state or several: call `f` once `view.state` has all of them, and again after each change of one,
   * whether this window, another window or a script made it.
   *
   * For the output, `'output'`, or a piece of it, such as `'output/counts'`, call `f` with its value now and after each change. With a `part`, such as
   * `{ from: 1, to: 100 }`, only these entries come from the workspace. The function that `follow` gives back asks for another part, as when the user scrolls.
   */
  follow(names: string | string[], f: (value?: any) => unknown, part?: Entries): (part: Entries) => void
}

/** The entries of a list, or the rows of a table, to read, counted from 1, with both ends. */
export type Entries = { from: number; to: number }

/**
 * Draws one view into `el`. Most renderers need `view` alone, and `ws` reaches any other address of the workspace. A renderer may return a function,
 * which the window calls when it draws the view again or closes, after it ended the subscriptions of `ws`.
 */
export type Renderer = (el: HTMLElement, view: View, ws: Workspace) => unknown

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

/** The states that only the renderer of each kind uses, by name, each with its starting value. */
export const drawingStates = new Map<string, Record<string, unknown>>()

/**
 * Draw every view of `kind` with `draw`. `state` gives the states that only `draw` uses, such as the width of a column, each with its starting value. The workspace shares
 * and saves them as any state, and the code of the view in Julia never gets them.
 */
export function renderer(kind: string, draw: Renderer, state?: Record<string, unknown>): Renderer {
  renderers.set(kind, draw)
  if (state) drawingStates.set(kind, state)
  return draw
}
