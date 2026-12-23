// A range that is selected in one plot, and the plot under it that shows only this range. The colour of the range widens from the
// first plot to the second:
//
//     ┌────────────┬────┬──────────────┐
//     │ all days   │    │              │
//     └────────────┴────┴──────────────┘
//               ╱        ╲
//          ╱                  ╲
//     ┌────────────────────────────────┐
//     │ selected days                  │
//     └────────────────────────────────┘

import { scaleOf } from './fit.js'

/** Return a function that draws the colour in `el`, between the element `range` and the axes of `plot`. */
export function widen(el, range, plot) {
  el.insertAdjacentHTML('beforeend', '<svg class="zoom" aria-hidden="true"><path/><path/></svg>')
  const [area, sides] = el.lastElementChild.children
  return () => {
    const at = el.getBoundingClientRect(),
      from = range.getBoundingClientRect(),
      to = plot.frame(),
      scale = scaleOf(el),
      point = (x, y) => `${((x - at.left) / scale).toFixed(1)} ${((y - at.top) / scale).toFixed(1)}`,
      [a, b, c, d] = [point(from.left, from.bottom), point(from.right, from.bottom), point(to.right, to.top), point(to.left, to.top)]
    area.setAttribute('d', `M${a}L${b}L${c}L${d}Z`)
    sides.setAttribute('d', `M${a}L${d}M${b}L${c}`)
  }
}
