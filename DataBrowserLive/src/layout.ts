// The tiling layout as a value: a tree of splits that divides the screen among windows.
// The shell keeps this value in the workspace at the address `layout`.

/**
 * A window: `id` names the window, and `view` is the id of the view it shows, or the address of a
 * terminal or a REPL, such as `terminal/3f2a`. `label` is the label given to that terminal or REPL;
 * a view keeps its label in the workspace.
 */
export type Leaf = { id: string; view: string; label?: string }

/**
 * A split divides its area between two layouts: `second` is to the right of `first`, or below it.
 * `ratio` is the share of the area that `first` takes, between 0 and 1.
 */
export type Split = { split: 'right' | 'down'; ratio: number; first: Layout; second: Layout }

export type Layout = Leaf | Split

/** A part of the screen, in fractions of its width and height. */
export type Rect = { x: number; y: number; w: number; h: number }

export type Direction = 'left' | 'right' | 'up' | 'down'

export const isSplit = (node: Layout): node is Split => 'split' in node

/** The windows of a layout, from the top left. */
export function leaves(node: Layout): Leaf[] {
  return isSplit(node) ? [...leaves(node.first), ...leaves(node.second)] : [node]
}

/** The splits that contain the window `id`, the nearest first. */
export function ancestors(node: Layout, id: string): Split[] | undefined {
  if (!isSplit(node)) return node.id === id ? [] : undefined
  const below = ancestors(node.first, id) ?? ancestors(node.second, id)
  return below && [...below, node]
}

/** The layout `node` with `by` in the place of `target`. */
export function replace(node: Layout, target: Layout, by: Layout): Layout {
  if (node === target) return by
  if (!isSplit(node)) return node
  return { ...node, first: replace(node.first, target, by), second: replace(node.second, target, by) }
}

/** The layout `node` with the window `leaf` beside `target`, on its side `side`: the two share the place of `target` in halves. */
export function insert(node: Layout, target: Layout, leaf: Leaf, side: Direction): Layout {
  const split = side === 'left' || side === 'right' ? 'right' : 'down'
  const [first, second] = side === 'left' || side === 'up' ? [leaf, target] : [target, leaf]
  return replace(node, target, { split, ratio: 0.5, first, second })
}

/** The layout `node` without the window `leaf`: the other side of its split takes its place. The last window stays. */
export function remove(node: Layout, leaf: Leaf): Layout {
  const parent = ancestors(node, leaf.id)?.[0]
  if (!parent) return node
  return replace(node, parent, parent.first === leaf ? parent.second : parent.first)
}

/** A layout with one window for each view: the first takes the left half, the others share the right half. */
export function tile(views: string[]): Layout | undefined {
  const stack = (ids: string[]): Layout => {
    const leaf = { id: `w-${ids[0]}`, view: ids[0] }
    return ids.length === 1 ? leaf : { split: 'down', ratio: 1 / ids.length, first: leaf, second: stack(ids.slice(1)) }
  }
  if (views.length < 2) return views.length ? stack(views) : undefined
  return { split: 'right', ratio: 0.5, first: stack(views.slice(0, 1)), second: stack(views.slice(1)) }
}

/** Divide `rect` among the windows of `node`: fill `rects` by window id, and list each split with its area in `borders`. */
export function place(node: Layout, rect: Rect, rects: Map<string, Rect>, borders: { split: Split; rect: Rect }[]) {
  if (!isSplit(node)) {
    rects.set(node.id, rect)
    return
  }
  borders.push({ split: node, rect })
  const { x, y, w, h } = rect
  if (node.split === 'right') {
    place(node.first, { x, y, w: w * node.ratio, h }, rects, borders)
    place(node.second, { x: x + w * node.ratio, y, w: w * (1 - node.ratio), h }, rects, borders)
  } else {
    place(node.first, { x, y, w, h: h * node.ratio }, rects, borders)
    place(node.second, { x, y: y + h * node.ratio, w, h: h * (1 - node.ratio) }, rects, borders)
  }
}

/** The nearest window in `direction` from the window `id`, among those that face it. */
export function neighbor(rects: Map<string, Rect>, id: string, direction: Direction): string | undefined {
  const from = rects.get(id)
  if (!from) return
  let best: string | undefined
  let nearest = Infinity
  for (const [other, to] of rects) {
    const sideways = direction === 'left' || direction === 'right'
    // The distance to the other window along the direction, and the length of the side that the two share.
    const gap = { right: to.x - from.x - from.w, left: from.x - to.x - to.w, down: to.y - from.y - from.h, up: from.y - to.y - to.h }[direction]
    const shared = sideways
      ? Math.min(from.y + from.h, to.y + to.h) - Math.max(from.y, to.y)
      : Math.min(from.x + from.w, to.x + to.w) - Math.max(from.x, to.x)
    if (other === id || gap < -1e-9 || shared < 1e-9 || gap > nearest - 1e-9) continue
    best = other
    nearest = gap
  }
  return best
}
