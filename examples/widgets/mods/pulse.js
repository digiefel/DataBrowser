// The widget for `Pulse(2, 0.8)` in the code: a drawing of the pulse, whose corner sets the width and the height, and a slider for each.
// `constant` is the call in the code, and its parts are the two numbers.
export default {
  widget: 'pulse',
  render(el, constant) {
    const [width, height] = constant.parts
    // The drawing shows 8 ms and 1.5 V, as the plot does.
    const [size, tall] = [240, 90]
    const x = () => (Number(width.text) / 8) * size
    const y = () => tall - (Number(height.text) / 1.5) * tall
    const drawing = document.createElement('div')
    drawing.innerHTML = `<svg width="${size}" height="${tall}" style="touch-action: none; border: 1px solid var(--line); border-radius: 4px">
      <path fill="none" stroke="var(--accent)" stroke-width="2"/><circle r="6" fill="var(--accent)" style="cursor: move"/></svg>`
    const [svg, path, corner] = ['svg', 'path', 'circle'].map(name => drawing.querySelector(name))
    const draw = () => {
      path.setAttribute('d', `M0 ${tall - 1}V${y()}H${x()}V${tall - 1}H${size}`)
      corner.setAttribute('cx', x())
      corner.setAttribute('cy', y())
    }
    // The sliders change the two numbers too.
    constant.follow(draw)
    draw()

    corner.onpointerdown = event => corner.setPointerCapture(event.pointerId)
    corner.onpointermove = event => {
      if (!corner.hasPointerCapture(event.pointerId)) return
      const { left, top } = svg.getBoundingClientRect()
      const [across, up] = [(event.clientX - left) / size, 1 - (event.clientY - top) / tall].map(part => Math.min(1, Math.max(0.02, part)))
      // The plot follows, and the file stays as it is until the end of the drag.
      width.try((8 * across).toFixed(1))
      height.try((1.5 * up).toFixed(2))
    }
    corner.onlostpointercapture = () => constant.save(constant.text)

    const numbers = document.createElement('div')
    for (const part of [width, height]) part.render(numbers.appendChild(document.createElement('div')))
    // The element of a widget is a flex row.
    el.style.flexDirection = 'column'
    el.append(drawing, numbers)
  },
}
