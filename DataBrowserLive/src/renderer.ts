// The renderers of this client: one function for each kind of view it can draw.

import type { Runtime } from './runtime'

/**
 * A view as its renderer sees it. The declaration is in the project; `inputs`, `outputs` and
 * `state` map each declared field to its address, for example `view.inputs.rows`.
 */
export type View = {
  id: string
  kind: string
  inputs: Record<string, string>
  outputs: Record<string, string>
  state: Record<string, string>
}

/** Draws one view into `el`, and reaches the workspace only through `rt`. */
export type Renderer = (el: HTMLElement, rt: Runtime, view: View) => unknown

/** The renderer of each kind of view. */
export const renderers = new Map<string, Renderer>()

/** Draw every view of `kind` with `draw`. */
export function renderer(kind: string, draw: Renderer): Renderer {
  renderers.set(kind, draw)
  return draw
}
