// The small drawing of a list or a matrix of numbers at the end of a line of code. The host makes the values (see `sketch` in Julia).

import { THEME_CHANGED } from './theme'
import { element } from './data'

// `values` goes through one column after the other. A list has two rows: the least and the greatest value of each part of it.
export type Sketch = { curve: boolean; size: [number, number]; low: number; high: number; values: (number | null)[] }

const short = (value: number) => String(Number(value.toPrecision(3)))

/** Draw `sketch` as high as a line of code. A list is a curve and a matrix an image. The least and the greatest value stand beside it. */
export function sketch({ curve, size: [rows, columns], low, high, values }: Sketch): HTMLElement {
  const shown = element('span', 'sketch')
  const canvas = document.createElement('canvas')
  const spread = high - low || 1
  const pen = canvas.getContext('2d')!
  if (curve) {
    // One part of the list is 2 CSS pixels wide.
    const [width, height] = [2 * columns, 14]
    Object.assign(canvas, { width: 2 * width, height: 2 * height })
    Object.assign(canvas.style, { width: `${width}px`, height: `${height}px` })
    pen.scale(2, 2)
    pen.lineWidth = 1.2
    pen.lineJoin = 'round'
    pen.beginPath()
    const y = (value: number) => (high === low ? height / 2 : 1 + ((high - value) / spread) * (height - 2))
    let before = false
    for (let i = 0; i < columns; i++) {
      const [least, greatest] = [values[2 * i], values[2 * i + 1]]
      if (least == null || greatest == null) {
        before = false
        continue
      }
      if (before) pen.lineTo(2 * i + 1, y(least))
      else pen.moveTo(2 * i + 1, y(least))
      pen.lineTo(2 * i + 1, y(greatest))
      before = true
    }
    // A canvas has no color of its own from the style sheet.
    const stroke = () => {
      if (!canvas.isConnected) return window.removeEventListener(THEME_CHANGED, stroke)
      pen.clearRect(0, 0, width, height)
      pen.strokeStyle = getComputedStyle(canvas).color
      pen.stroke()
    }
    requestAnimationFrame(stroke)
    window.addEventListener(THEME_CHANGED, stroke)
  } else {
    Object.assign(canvas, { width: columns, height: rows })
    const image = pen.createImageData(columns, rows)
    values.forEach((value, i) => {
      if (value == null) return
      const at = 4 * ((i % rows) * columns + Math.floor(i / rows))
      const light = Math.round((255 * (value - low)) / spread)
      image.data.set([light, light, light, 255], at)
    })
    pen.putImageData(image, 0, 0)
    canvas.className = 'cells'
  }
  shown.append(canvas, `${short(low)} … ${short(high)}`)
  return shown
}
