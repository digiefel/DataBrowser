// Draws a CrossSection (see device.jl): the potential as colors with equipotential lines, and the
// rectangles on top, which the mouse moves and resizes. Each change is written to the state `shapes`.
const NS = 'http://www.w3.org/2000/svg'
// Color stops from the lowest to the highest potential.
const STOPS = [[68, 1, 84], [59, 82, 139], [33, 145, 140], [94, 201, 98], [253, 231, 37]]
const color = t => {
  const u = Math.min(Math.max(t, 0), 1) * (STOPS.length - 1), k = Math.min(Math.floor(u), STOPS.length - 2)
  return STOPS[k].map((c, n) => Math.round(c + (STOPS[k + 1][n] - c) * (u - k)))
}

function node(tag, attributes = {}, parent) {
  const el = document.createElementNS(NS, tag)
  for (const [name, value] of Object.entries(attributes)) el.setAttribute(name, value)
  parent?.appendChild(el)
  return el
}

// The rows above and below the drawing have fixed heights, so that the place of a point on screen
// follows from the size of the view alone: `screen_position` in handover.jl uses these sizes, in pixels.
export default {
  view: 'CrossSection',
  render(el, rt, view) {
    el.innerHTML = `
      <div style="display:flex;flex-direction:column;height:100%;gap:6px;padding:8px;box-sizing:border-box;font:13px sans-serif">
        <div style="flex:none;height:60px;overflow:auto;display:flex;flex-wrap:wrap;gap:6px;align-items:center;align-content:flex-start">
          <button data-do="metal">+ Metal</button>
          <button data-do="insulator">+ Insulator</button>
          <span data-part="form" style="display:flex;flex-wrap:wrap;gap:6px;align-items:center"></span>
        </div>
        <div data-part="stage" style="flex:1;min-height:0"></div>
        <div style="flex:none;height:18px;overflow:hidden;white-space:nowrap;display:flex;gap:8px;align-items:center">
          <span data-part="low"></span>
          <span style="width:160px;height:10px;background:linear-gradient(to right,${STOPS.map(c => `rgb(${c})`)})"></span>
          <span data-part="high"></span>
          <span data-part="probe" style="margin-left:auto"></span>
        </div>
      </div>`
    const part = name => el.querySelector(`[data-part="${name}"]`)
    let width = 400, height = 300, shapes = [], field, selected, drag, sliding = false, sent = 0, timer

    const svg = node('svg', { viewBox: `-4 -4 ${width + 8} ${height + 8}`, tabindex: 0 }, part('stage'))
    svg.style.cssText = 'width:100%;height:100%;display:block;touch-action:none;outline:none;user-select:none'
    node('rect', { width, height, fill: '#eee', stroke: '#888' }, svg)
    const image = node('image', { width, height, preserveAspectRatio: 'none' }, svg)
    const contours = node('path', { fill: 'none', stroke: 'white', 'stroke-opacity': 0.6, 'stroke-width': 0.6 }, svg)
    const layer = node('g', {}, svg)

    const write = () => {
      clearTimeout(timer)
      timer = undefined
      sent = Date.now()
      rt.write(view.state.shapes, shapes)
    }
    // At most one write every 30 ms while the mouse moves. The window then reads the newest potential
    // as often as the host computes it.
    const writeSoon = () => { timer ??= setTimeout(write, Math.max(0, sent + 30 - Date.now())) }

    // The mouse position in nm, with y upward.
    const at = event => {
      const p = new DOMPoint(event.clientX, event.clientY).matrixTransform(svg.getScreenCTM().inverse())
      return [p.x, height - p.y]
    }

    function drawShapes() {
      layer.replaceChildren()
      const unit = 1 / (svg.getScreenCTM()?.a || 2) // nm per pixel
      shapes.forEach((s, index) => {
        const metal = s.type === 'metal', y = height - s.y - s.h
        const rect = node('rect', {
          x: s.x, y, width: s.w, height: s.h,
          fill: metal ? '#999' : 'white', 'fill-opacity': metal ? 0.55 : 0.04,
          stroke: index === selected ? '#e00' : metal ? '#222' : 'white',
          'stroke-width': (index === selected ? 2.5 : 1.5) * unit,
          ...(metal || index === selected ? {} : { 'stroke-dasharray': `${6 * unit} ${3 * unit}` }),
        }, layer)
        rect.dataset.shape = index
        rect.style.cursor = 'move'
        const text = node('text', {
          x: s.x + 4 * unit, y: y + 13 * unit, 'font-size': 11 * unit, fill: 'black', stroke: 'white',
          'stroke-width': 3 * unit, 'paint-order': 'stroke', 'pointer-events': 'none',
        }, layer)
        text.textContent = `${s.name} ${metal ? s.value + ' V' : 'ε ' + s.value}`
      })
      const s = shapes[selected]
      if (!s) return
      // A handle at each corner and side: -1, 0 or 1 along x and y.
      for (const i of [-1, 0, 1]) for (const j of [-1, 0, 1]) {
        if (!i && !j) continue
        const handle = node('rect', {
          x: s.x + s.w * (i + 1) / 2 - 4 * unit, y: height - s.y - s.h * (j + 1) / 2 - 4 * unit,
          width: 8 * unit, height: 8 * unit, fill: 'white', stroke: '#e00', 'stroke-width': unit,
        }, layer)
        handle.dataset.shape = selected
        handle.dataset.i = i
        handle.dataset.j = j
        handle.style.cursor = !i ? 'ns-resize' : !j ? 'ew-resize' : i === j ? 'nesw-resize' : 'nwse-resize'
      }
    }

    // The fields of the selected shape.
    function drawForm() {
      const form = part('form'), s = shapes[selected]
      if (form.contains(document.activeElement)) return
      form.replaceChildren()
      if (!s) return void (form.textContent = 'Click a shape to edit it.')
      const input = (label, key, size) => {
        const wrap = document.createElement('label'), box = document.createElement('input')
        wrap.textContent = label + ' '
        box.value = s[key]
        box.style.width = size
        box.onchange = () => {
          const value = key === 'name' ? box.value : Number(box.value)
          const bad = key !== 'name' && (box.value === '' || !Number.isFinite(value) ||
            ((key === 'w' || key === 'h') && value <= 0) || (key === 'value' && s.type === 'insulator' && value <= 0))
          if (bad) return void (box.value = s[key])
          shapes[selected][key] = value
          if (slider && key === 'value') slider.value = value
          drawShapes()
          write()
        }
        wrap.appendChild(box)
        form.appendChild(wrap)
        return box
      }
      let slider
      input('Name', 'name', '80px')
      const type = document.createElement('select')
      for (const t of ['metal', 'insulator']) type.add(new Option(t, t))
      type.value = s.type
      type.onchange = () => {
        shapes[selected].type = type.value
        shapes[selected].value = type.value === 'metal' ? 0 : 3.9
        type.blur()
        drawShapes(); drawForm(); write()
      }
      form.appendChild(type)
      const box = input(s.type === 'metal' ? 'Voltage (V)' : 'Permittivity ε', 'value', '56px')
      if (s.type === 'metal') {
        slider = document.createElement('input')
        Object.assign(slider, { type: 'range', min: -5, max: 5, step: 0.1, value: s.value, title: 'Voltage, -5 to 5 V' })
        slider.oninput = () => {
          sliding = true
          shapes[selected].value = Number(slider.value)
          box.value = slider.value
          drawShapes(); writeSoon()
        }
        // The slider gives up the focus, so that the fields follow the next shape or drag.
        slider.onchange = () => { sliding = false; slider.blur(); write() }
        form.appendChild(slider)
      }
      for (const key of ['x', 'y', 'w', 'h']) input(key, key, '40px')
      for (const [label, action] of [['To front', 'front'], ['To back', 'back'], ['Delete', 'delete']]) {
        const button = document.createElement('button')
        button.textContent = label
        button.onclick = () => act(action)
        form.appendChild(button)
      }
    }

    function act(action) {
      if (action === 'metal' || action === 'insulator') {
        const count = shapes.filter(s => s.type === action).length + 1
        shapes.push({ name: `${action} ${count}`, type: action, value: action === 'metal' ? 0 : 3.9, x: 20, y: 220, w: 60, h: 40 })
        selected = shapes.length - 1
      } else if (!shapes[selected]) return
      else {
        const [s] = shapes.splice(selected, 1)
        if (action === 'front') selected = shapes.push(s) - 1
        else if (action === 'back') { shapes.unshift(s); selected = 0 }
        else selected = -1
      }
      document.activeElement?.blur()
      drawShapes(); drawForm(); write()
    }
    for (const button of el.querySelectorAll('[data-do]')) button.onclick = () => act(button.dataset.do)

    svg.onpointerdown = event => {
      svg.focus()
      const { shape, i, j } = event.target.dataset
      selected = shape === undefined ? -1 : Number(shape)
      if (selected >= 0) {
        const [x, y] = at(event)
        drag = { x, y, start: { ...shapes[selected] }, i: i === undefined ? undefined : Number(i), j: Number(j), moved: false }
        svg.setPointerCapture(event.pointerId)
      }
      drawShapes(); drawForm()
    }
    svg.onpointermove = event => {
      const [x, y] = at(event)
      probe(x, y)
      if (!drag) return
      const s = shapes[selected], from = drag.start
      const dx = Math.round(x - drag.x), dy = Math.round(y - drag.y)
      if (!drag.moved && !dx && !dy) return
      drag.moved = true
      const clamp = (v, low, high) => Math.min(Math.max(v, low), high)
      // Move the whole side [a, a + size], or one of its ends.
      const along = (a, size, d, end, limit) => {
        if (end === undefined) return [clamp(a + d, 0, limit - size), size]
        if (end === 1) return [a, clamp(size + d, 1, limit - a)]
        if (end === -1) { const b = clamp(a + d, 0, a + size - 1); return [b, a + size - b] }
        return [a, size]
      }
      ;[s.x, s.w] = along(from.x, from.w, dx, drag.i, width)
      ;[s.y, s.h] = along(from.y, from.h, dy, drag.i === undefined ? undefined : drag.j, height)
      drawShapes(); drawForm(); writeSoon()
    }
    svg.onpointerup = svg.onpointercancel = () => {
      if (drag?.moved) write()
      drag = undefined
    }
    svg.onpointerleave = () => { part('probe').textContent = '' }
    svg.onkeydown = event => {
      const step = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, 1], ArrowDown: [0, -1] }[event.key]
      const s = shapes[selected]
      if (!s || event.altKey || event.ctrlKey || event.metaKey) return
      if (event.key === 'Delete' || event.key === 'Backspace') act('delete')
      else if (step) {
        s.x += step[0]
        s.y += step[1]
        drawShapes(); drawForm(); writeSoon()
      } else return
      event.preventDefault()
    }

    function probe(x, y) {
      let text = ''
      if (x >= 0 && x < width && y >= 0 && y < height) {
        text = `x ${x.toFixed(0)} nm, y ${y.toFixed(0)} nm`
        if (field) text += `, V = ${field.potential[Math.floor(y / height * field.ny) * field.nx + Math.floor(x / width * field.nx)].toFixed(3)} V`
      }
      part('probe').textContent = text
    }

    function drawPotential(output) {
      field = output.solved ? output : undefined
      part('low').textContent = part('high').textContent = ''
      if (!field) {
        image.removeAttribute('href')
        contours.removeAttribute('d')
        part('low').textContent = 'Add a metal: without one, nothing fixes the potential.'
        return
      }
      const { nx, ny } = field
      const V = field.potential = new Float32Array(field.potential.slice().buffer)
      let low = Infinity, high = -Infinity
      for (const v of V) { low = Math.min(low, v); high = Math.max(high, v) }
      // With one voltage everywhere, the potential is uniform up to rounding.
      const span = high - low > 1e-4 ? high - low : 0
      part('low').textContent = `${+low.toFixed(3)} V`
      part('high').textContent = `${+high.toFixed(3)} V`
      const canvas = document.createElement('canvas')
      canvas.width = nx
      canvas.height = ny
      const pixels = new ImageData(nx, ny)
      for (let j = 0; j < ny; j++) for (let i = 0; i < nx; i++) {
        pixels.data.set([...color(span ? (V[j * nx + i] - low) / span : 0), 255], ((ny - 1 - j) * nx + i) * 4)
      }
      canvas.getContext('2d').putImageData(pixels, 0, 0)
      image.setAttribute('href', canvas.toDataURL())
      // Nine equipotential lines, by marching over the squares between sample points.
      let d = ''
      for (let n = 1; n < 10 && span; n++) {
        const level = low + span * n / 10
        for (let j = 0; j < ny - 1; j++) for (let i = 0; i < nx - 1; i++) {
          const k0 = j * nx + i, above = V[k0] > level
          if (above === V[k0 + 1] > level && above === V[k0 + nx] > level && above === V[k0 + nx + 1] > level) continue
          const corners = [[i, j], [i + 1, j], [i + 1, j + 1], [i, j + 1]].map(([a, b]) => [a, b, V[b * nx + a] - level])
          const cuts = []
          corners.forEach(([a, b, v], k) => {
            const [c, e, w] = corners[(k + 1) % 4]
            if ((v > 0) === (w > 0)) return
            const t = v / (v - w)
            cuts.push(`${(a + (c - a) * t + 0.5) * width / nx} ${height - (b + (e - b) * t + 0.5) * height / ny}`)
          })
          for (let k = 0; k + 1 < cuts.length; k += 2) d += `M${cuts[k]}L${cuts[k + 1]}`
        }
      }
      contours.setAttribute('d', d)
    }

    rt.subscribe(`view/${view.id}/output`, async () => {
      const reply = await rt.read(`view/${view.id}/output`)
      if (reply.kind !== 'output') return
      // While the mouse drags, the window keeps its own shapes.
      if (!drag && !sliding && timer === undefined) {
        shapes = reply.output.shapes.map(s => ({ ...s }))
        // At first the last metal is selected, so that its voltage is at hand.
        selected ??= shapes.map(s => s.type).lastIndexOf('metal')
        if (selected >= shapes.length) selected = -1
      }
      drawPotential(reply.output)
      drawShapes(); drawForm()
    })
    const resize = new ResizeObserver(() => drawShapes())
    resize.observe(svg)
    return () => { resize.disconnect(); clearTimeout(timer) }
  },
}
