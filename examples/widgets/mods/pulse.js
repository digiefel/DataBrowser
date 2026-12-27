// Draws a `PulseView`, the view that opens below `Pulse(2, 0.8)` in the code: the pulse, whose corner sets the width and the height.
export default {
  view: 'PulseView',
  render(el, rt, view) {
    // The drawing shows 8 ms and 1.5 V, as the plot does.
    const [size, tall] = [240, 90]
    el.innerHTML = `<svg width="${size}" height="${tall}" style="touch-action: none; margin: 8px; border: 1px solid var(--line); border-radius: 4px">
      <path fill="none" stroke="var(--accent)" stroke-width="2"/><circle r="6" fill="var(--accent)" style="cursor: move"/></svg>`
    const [svg, path, corner] = ['svg', 'path', 'circle'].map(name => el.querySelector(name))
    view.follow(['width', 'height'], () => {
      const x = (view.state.width / 8) * size
      const y = tall - (view.state.height / 1.5) * tall
      path.setAttribute('d', `M0 ${tall - 1}V${y}H${x}V${tall - 1}H${size}`)
      corner.setAttribute('cx', x)
      corner.setAttribute('cy', y)
    })

    corner.onpointerdown = event => corner.setPointerCapture(event.pointerId)
    // During the drag, the plot follows and the file stays as it is. The code view saves the last value when the user lets go.
    corner.onpointermove = event => {
      if (!corner.hasPointerCapture(event.pointerId)) return
      const { left, top } = svg.getBoundingClientRect()
      const [across, up] = [(event.clientX - left) / size, 1 - (event.clientY - top) / tall].map(part => Math.min(1, Math.max(0.02, part)))
      view.write({ width: Number((8 * across).toFixed(1)), height: Number((1.5 * up).toFixed(2)) })
    }
  },
}
