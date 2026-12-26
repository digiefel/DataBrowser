// Draws the potential as colors and the shapes on top. A drag moves a shape, a drag of its upper right corner
// resizes it, and a double click asks for its voltage or permittivity.
const WIDTH = 400, HEIGHT = 300

export default {
  view: 'FieldView',
  render(el, rt, view) {
    const canvas = document.createElement('canvas')
    canvas.style.cssText = 'width: 100%; height: 100%; display: block'
    el.replaceChildren(canvas)
    const field = document.createElement('canvas')
    let shapes = [], held

    const place = () => {
      const scale = Math.min(canvas.clientWidth / WIDTH, canvas.clientHeight / HEIGHT)
      return { scale, left: (canvas.clientWidth - scale * WIDTH) / 2, top: (canvas.clientHeight - scale * HEIGHT) / 2 }
    }
    const draw = () => {
      const { scale, left, top } = place()
      canvas.width = canvas.clientWidth
      canvas.height = canvas.clientHeight
      const pen = canvas.getContext('2d')
      if (field.width) pen.drawImage(field, left, top, scale * WIDTH, scale * HEIGHT)
      for (const [x, y, w, h, metal, value] of shapes) {
        pen.strokeStyle = metal ? 'black' : 'gray'
        pen.strokeRect(left + scale * x, top + scale * (HEIGHT - y - h), scale * w, scale * h)
        pen.fillText(metal ? value + ' V' : 'ε ' + value, left + scale * x + 4, top + scale * (HEIGHT - y) - 4)
      }
    }
    rt.subscribe(view.state.shapes, async () => {
      const reply = await rt.read(view.state.shapes)
      if (!held) shapes = (reply.value ?? reply.values).map(shape => Array.from(shape))
      draw()
    })
    rt.subscribe(view.output, async () => {
      const { values, shape: [nx, ny] } = await rt.read(view.output + '/potential')
      field.width = nx
      field.height = ny
      const image = new ImageData(nx, ny)
      const low = Math.min(...shapes.filter(s => s[4]).map(s => s[5]), 0), high = Math.max(...shapes.filter(s => s[4]).map(s => s[5]), 0)
      for (let j = 0; j < ny; j++) for (let i = 0; i < nx; i++) {
        const t = 255 * (values[i + nx * j] - low) / (high - low || 1)
        image.data.set([t, 140, 255 - t, 255], 4 * (i + nx * (ny - 1 - j)))
      }
      field.getContext('2d').putImageData(image, 0, 0)
      draw()
    })
    const point = event => {
      const { scale, left, top } = place(), box = canvas.getBoundingClientRect()
      return [(event.clientX - box.left - left) / scale, HEIGHT - (event.clientY - box.top - top) / scale]
    }
    const under = ([px, py]) => shapes.findLast(([x, y, w, h]) => x <= px && px <= x + w && y <= py && py <= y + h)
    canvas.onpointerdown = event => {
      const at = point(event), shape = under(at)
      if (!shape) return
      canvas.setPointerCapture(event.pointerId)
      const corner = Math.hypot(shape[0] + shape[2] - at[0], shape[1] + shape[3] - at[1]) < 6
      held = { shape, at, from: [...shape], corner }
    }
    canvas.onpointermove = event => {
      if (!held) return
      const at = point(event), { shape, from, corner } = held, first = corner ? 2 : 0
      for (const k of [0, 1]) shape[first + k] = Math.max(corner ? 2 : -Infinity, from[first + k] + at[k] - held.at[k])
      rt.write(view.state.shapes, shapes)
      draw()
    }
    canvas.onpointerup = () => (held = undefined)
    canvas.ondblclick = event => {
      const shape = under(point(event))
      if (!shape) return
      const input = document.createElement('input')
      input.value = shape[5]
      input.style.cssText = 'position: absolute; left: 8px; bottom: 8px; width: 80px'
      input.onchange = () => ((shape[5] = Number(input.value)), rt.write(view.state.shapes, shapes), input.remove())
      el.append(input)
      input.focus()
    }
    const size = new ResizeObserver(draw)
    size.observe(canvas)
    return () => size.disconnect()
  },
}
