// A plot of points on a canvas, with the axes of a Makie figure. The plots below the opening use it, because they are small and
// stand still between two clicks.
import { scaleOf } from './fit.js'

const PAD = { left: 76, right: 18, top: 16, bottom: 54 }
const ticks = ([a, b], most) => {
  const raw = (b - a) / most,
    ten = 10 ** Math.floor(Math.log10(raw)),
    step = [1, 2, 5, 10].find(m => m * ten >= raw * 0.999) * ten,
    digits = Math.max(0, -Math.floor(Math.log10(step) + 1e-9)),
    out = []
  for (let k = Math.ceil(a / step - 1e-6); k * step <= b + step * 1e-6; k++) out.push([k * step, (k * step).toFixed(digits)])
  return out
}
/** Return a function that draws a list of series, each with `x`, `y` and the name of the CSS variable of its colour. The label of the
    y axis can be a list of texts, each with such a name. `fill` is the colour behind the points.

    The method `zoom` shows another range of the x axis, `at` gives the pixel of a value on that axis, `value` gives the value at a
    pixel, and `frame` gives the sides of the axes on the screen. */
export function makePlot(canvas, { x: xs, y: ys, xlabel, ylabel, fill }) {
  let series = []
  const under = xlabel ? PAD.bottom : 30,
    names = typeof ylabel === 'string' ? [[ylabel, '--text']] : ylabel
  const draw = () => {
    const w = canvas.clientWidth,
      h = canvas.clientHeight,
      d = Math.min(devicePixelRatio, 3),
      style = getComputedStyle(canvas),
      value = name => {
        canvas.style.color = `var(${name})`
        return style.color
      }
    if (!w || !h) return
    canvas.width = w * d
    canvas.height = h * d
    const c = canvas.getContext('2d'),
      text = value('--text'),
      grid = value('--grid')
    c.scale(d, d)
    const X = v => PAD.left + ((w - PAD.left - PAD.right) * (v - xs[0])) / (xs[1] - xs[0]),
      Y = v => h - under - ((h - PAD.top - under) * (v - ys[0])) / (ys[1] - ys[0])
    c.font = '13px Inter, sans-serif'
    if (fill) {
      c.globalAlpha = 0.09
      c.fillStyle = value(fill)
      c.fillRect(PAD.left, PAD.top, w - PAD.left - PAD.right, h - PAD.top - under)
      c.globalAlpha = 1
    }
    c.fillStyle = text
    c.strokeStyle = grid
    c.lineWidth = 1
    c.beginPath()
    c.textAlign = 'center'
    c.textBaseline = 'top'
    for (const [v, label] of ticks(xs, w < 420 ? 4 : 6)) {
      c.moveTo(Math.round(X(v)) + 0.5, PAD.top)
      c.lineTo(Math.round(X(v)) + 0.5, h - under)
      c.fillText(label, X(v), h - under + 8)
    }
    c.textAlign = 'right'
    c.textBaseline = 'middle'
    for (const [v, label] of ticks(ys, h < 260 ? 4 : 5)) {
      c.moveTo(PAD.left, Math.round(Y(v)) + 0.5)
      c.lineTo(w - PAD.right, Math.round(Y(v)) + 0.5)
      c.fillText(label, PAD.left - 8, Y(v))
    }
    c.stroke()
    c.textAlign = 'center'
    if (xlabel) c.fillText(xlabel, (PAD.left + w - PAD.right) / 2, h - 14)
    c.save()
    c.translate(16, (PAD.top + h - under) / 2)
    c.rotate(-Math.PI / 2)
    c.textAlign = 'left'
    const long = names.map(([name]) => c.measureText(name).width)
    let left = -long.reduce((a, b) => a + b, 14 * (names.length - 1)) / 2
    names.forEach(([name, color], i) => {
      c.fillStyle = value(color)
      c.fillText(name, left, 0)
      left += long[i] + 14
    })
    c.restore()
    for (const s of series) {
      c.fillStyle = value(s.color)
      c.beginPath()
      for (let i = 0; i < s.x.length; i++) {
        if (s.y[i] < ys[0] || s.y[i] > ys[1] || s.x[i] < xs[0] || s.x[i] > xs[1]) continue
        const px = X(s.x[i]),
          py = Y(s.y[i])
        c.moveTo(px + 1.4, py)
        c.arc(px, py, 1.4, 0, 7)
      }
      c.fill()
    }
    c.strokeStyle = text
    c.strokeRect(PAD.left + 0.5, PAD.top + 0.5, w - PAD.left - PAD.right, h - PAD.top - under)
    canvas.style.color = ''
  }
  new ResizeObserver(draw).observe(canvas)
  addEventListener('themechange', draw)
  const plot = all => {
    series = all
    draw()
  }
  const width = () => canvas.clientWidth - PAD.left - PAD.right
  plot.zoom = range => {
    xs = range
    draw()
  }
  plot.at = v => PAD.left + (width() * (v - xs[0])) / (xs[1] - xs[0])
  plot.frame = () => {
    const r = canvas.getBoundingClientRect(),
      s = scaleOf(canvas)
    return { left: r.left + s * PAD.left, right: r.right - s * PAD.right, top: r.top + s * PAD.top, bottom: r.bottom - s * under }
  }
  plot.value = px => xs[0] + ((xs[1] - xs[0]) * (px - PAD.left)) / width()
  return plot
}
