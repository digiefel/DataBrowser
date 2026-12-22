// Lines between two views, from the view that gives a value to the view that shows it.
//
//     ┌──────────────┬──────────────┐
//     │ Overview ■───┼───■ Plot     │
//     ├──────────────┼──────────────┤

/** Draw a line in `el` for each pair of `pairs`, from the right side of the first element to the view of the second one. The line
    turns at the left side of that view. If the view is under the title that the line starts from, as on a phone, the line goes down
    along the right side. */
export function link(el, pairs) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
  svg.setAttribute('class', 'links')
  svg.setAttribute('aria-hidden', 'true')
  el.append(svg)
  const draw = () => {
    const at = el.getBoundingClientRect(),
      place = x => {
        const r = x.getBoundingClientRect()
        return { left: Math.round(r.left - at.left), right: Math.round(r.right - at.left), y: Math.round((r.top + r.bottom) / 2 - at.top) }
      }
    svg.innerHTML = pairs
      .map(([from, to]) => {
        const a = place(from),
          { y } = place(to),
          start = a.right + 12,
          left = place(to.closest('.pane')).left,
          x = left > a.right ? left : from.closest('header') && place(from.closest('.pane')).right - 9
        if (!x) return ''
        const squares = [[start, a.y], [x, y]].map(([x, y]) => `<path class="end" d="M${x - 3.5} ${y - 3.5}h7v7h-7z"/>`)
        return `<path d="M${start} ${a.y}H${x}V${y}"/>${squares.join('')}`
      })
      .join('')
  }
  new ResizeObserver(draw).observe(el)
  document.fonts?.ready.then(draw)
}
