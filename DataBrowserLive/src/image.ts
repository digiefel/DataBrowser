// The display `image`: an image that Julia shows for a value, or an array of two or three dimensions
// with one pixel for each element.

import { display, type Value } from './data'
import type { Reply } from './runtime'

const PIXELS = 1024 // the largest width and height of an image, in elements of the array

// The MIME type of the image that Julia shows for a value, if any.
const picture = (probe: Reply) => (probe.kind === 'array' ? undefined : ['image/png', 'image/svg+xml'].find(type => probe.representations?.includes(type)))

// Draw an array, read at a reduced resolution when it has more elements than PIXELS in a dimension.
// A third dimension of 3 or 4 elements holds the colors red, green, blue and opacity; of any other,
// the image shows its first slice.
// TODO: a long and narrow array, such as a table of a million rows, is read with the same step in
// both dimensions, which leaves out most of its columns.
const pixels = (body: HTMLElement, { read }: Value, size: number[]) => async () => {
  const [height, width, depth = 1] = size
  const colors = size.length === 3 && (depth === 3 || depth === 4)
  const step = Math.max(1, Math.ceil(height / PIXELS), Math.ceil(width / PIXELS))
  const reply = await read({ ranges: [[0, height, step], [0, width, step], ...(size.length === 3 ? [[0, colors ? depth : 1] as [number, number]] : [])] })
  if (reply.kind !== 'array') return
  const [h, w] = reply.shape
  if (!h || !w) return body.replaceChildren()
  const values = Array.from(reply.values, Number)
  // Numbers up to 1 are fractions of the full brightness; for a single channel, the smallest
  // element is black and the largest white.
  let low = Infinity
  let high = -Infinity
  for (const value of values) if (Number.isFinite(value)) (low = Math.min(low, value)), (high = Math.max(high, value))
  const level = colors ? (value: number) => (high <= 1 ? value * 255 : value) : (value: number) => ((value - low) / (high - low || 1)) * 255
  const canvas = document.createElement('canvas')
  canvas.width = w
  canvas.height = h
  const image = new ImageData(w, h)
  for (let y = 0; y < h; y++)
    for (let x = 0; x < w; x++) {
      const at = y + x * h
      for (let c = 0; c < 3; c++) image.data[4 * (y * w + x) + c] = level(values[at + (colors ? c * h * w : 0)])
      image.data[4 * (y * w + x) + 3] = colors && depth === 4 ? level(values[at + 3 * h * w]) : 255
    }
  canvas.getContext('2d')!.putImageData(image, 0, 0)
  body.replaceChildren(canvas)
}

display('image', {
  fits: probe => probe.kind === 'structure' && !!picture(probe),
  as: probe => (probe.kind === 'array' || picture(probe) ? undefined : 'array'),
  draw(body, value) {
    const { probe, read } = value
    if (probe.kind === 'array') {
      if (probe.size.length !== 2 && probe.size.length !== 3) throw new Error(`An image needs an array of 2 or 3 dimensions, and this one has ${probe.size.length}`)
      return pixels(body, value, probe.size)
    }
    return async () => {
      const mime = picture(probe)!
      const reply = await read({ mime })
      if (reply.kind !== 'representation') return
      const image = document.createElement('img')
      image.src = URL.createObjectURL(new Blob([reply.bytes as BlobPart], { type: mime }))
      image.onload = () => URL.revokeObjectURL(image.src)
      body.replaceChildren(image)
    }
  },
})
