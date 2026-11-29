// The declaration is in Julia: kind :value, input items, and the state image and expanded. This
// client draws every view of kind :value with this renderer. The view shows the data of each item
// of its input, which is a Julia value of any type, by the kind that a read gives it:
//
//     kind        drawn as
//     table       a table, of the rows and the columns on screen
//     array       a grid of numbers, of the elements on screen; or an image, when the state `image` says so
//     text        text, read in pieces as it scrolls
//     bytes       the bytes as hexadecimal numbers
//     scalar      the value
//     failure     the error of an item that failed
//     structure   an image, a page or the text that Julia shows for it; or the list of its fields,
//                 each of which opens to its own value
//
// The data of the item `id` is read through the input, with the path [id, 'data', ...].

import './value.css'
import './table.css'
import { cell, fill, ROW_HEIGHT, WIDTH, type Column } from './table'
import { around, renderer } from './renderer'
import { whole, type Part, type Reply } from './runtime'

const ITEMS = 20 // the number of items that the view shows
const TEXT = 1 << 16 // the number of bytes of a text read at once
const BYTES = 1 << 12 // the number of bytes shown
const FIELDS = 200 // the number of fields of a structure shown
const PIXELS = 1024 // the largest width and height of an image, in elements of the array

// A part that holds nothing: its reply gives the kind and the size of a value.
const NOTHING: Part = { rows: [0, 0], ranges: [[0, 0]], range: [0, 0], fields: [0, 0] }

export default renderer('value', (el, rt, view) => {
  el.classList.add('value')
  let image = false
  let expanded: string[] = []
  // The items on screen, each with its section and the function that draws its data again.
  let shown: { id: string; section: HTMLElement; redraw: () => Promise<void> }[] = []

  const read = (path: string[], part: Part = {}) => rt.read(view.inputs.items, { path, ...part })
  const element = (tag: string, className: string, text = '') => Object.assign(document.createElement(tag), { className, textContent: text })

  // Draw the rows and the columns on screen of a table of `total` rows, where `names(from, to)`
  // gives the names of the columns from the number `from` up to `to`, and `read` the cells.
  // Every column has the same width, so the columns on screen follow from the scroll position.
  const grid = (
    body: HTMLElement,
    total: number,
    count: number,
    names: (from: number, to: number) => string[],
    read: (rows: [number, number], columns: [number, number]) => Promise<(row: number, column: number) => unknown>,
    numbers: boolean,
  ) => {
    const header = element('div', 'header row')
    const spacer = element('div', 'spacer')
    const rows = element('div', 'rows')
    spacer.append(rows)
    body.classList.add('table')
    body.replaceChildren(header, spacer)
    spacer.style.height = `${total * ROW_HEIGHT}px`
    header.style.width = rows.style.width = spacer.style.width = `${(count + 1) * WIDTH}px`
    let drawing = false
    let again = false
    let drawn: [number, number] = [0, 0] // the rows drawn, `[first, last)`
    let left = 0 // the horizontal scroll position drawn
    const draw = async () => {
      again = true
      if (drawing) return
      drawing = true
      try {
        while (again) {
          again = false
          // A hidden table, as behind a zoomed window, keeps its rows until it shows again.
          if (!body.clientHeight) break
          const [first, below] = around(body, body.scrollTop, ROW_HEIGHT)
          const last = Math.min(total, below)
          left = body.scrollLeft
          const from = Math.max(0, Math.floor(body.scrollLeft / WIDTH) - 1)
          const to = Math.min(count, from + Math.ceil(body.clientWidth / WIDTH) + 2)
          const at = await read([first, last], [from, to])
          // The first column holds the number of each row, counted from 1 as in Julia.
          const columns: Column[] = [
            { name: '', left: body.scrollLeft, width: WIDTH / 2, number: true },
            ...names(from, to).map((name, n) => ({ name, left: WIDTH / 2 + (from + n) * WIDTH, width: WIDTH, number: numbers })),
          ]
          fill(header, rows, columns, first, last - first, (row, column) => (column.name === '' ? first + row + 1 : at(row, columns.indexOf(column) - 1)))
          header.firstElementChild?.classList.add('index')
          for (const row of rows.children) row.firstElementChild?.classList.add('index')
          drawn = [first, last]
        }
      } finally {
        drawing = false
      }
    }
    // A vertical scroll reads more rows only when the rows drawn no longer cover the screen and a screen around it.
    body.onscroll = () => (body.scrollLeft !== left || around(body, body.scrollTop, ROW_HEIGHT, drawn, total) !== drawn) && draw()
    new ResizeObserver(draw).observe(body)
    return draw
  }

  // Draw an array of two or three dimensions as an image: each element is one pixel, read at a
  // reduced resolution when the array has more elements than PIXELS. A third dimension of 3 or 4
  // elements holds the colors red, green, blue and opacity; of any other, the image shows its first slice.
  const picture = (body: HTMLElement, path: string[], size: number[]) => async () => {
    const [height, width, depth = 1] = size
    const colors = size.length === 3 && (depth === 3 || depth === 4)
    const step = Math.max(1, Math.ceil(height / PIXELS), Math.ceil(width / PIXELS))
    const reply = await read(path, { ranges: [[0, height, step], [0, width, step], [0, colors ? depth : 1]] })
    if (reply.kind !== 'array') return
    const [h, w] = reply.shape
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
    const pixels = new ImageData(w, h)
    for (let y = 0; y < h; y++)
      for (let x = 0; x < w; x++) {
        const at = y + x * h
        for (let c = 0; c < 3; c++) pixels.data[4 * (y * w + x) + c] = level(values[at + (colors ? c * h * w : 0)])
        pixels.data[4 * (y * w + x) + 3] = colors && depth === 4 ? level(values[at + 3 * h * w]) : 255
      }
    canvas.getContext('2d')!.putImageData(pixels, 0, 0)
    body.classList.remove('table')
    body.replaceChildren(canvas)
  }

  // Draw the value at `path` in `body`, by its kind, and return the function that draws it again
  // after a new revision. `probe` is the reply to a read of no part of the value.
  const draw = (body: HTMLElement, path: string[], probe: Reply): (() => Promise<unknown>) => {
    body.className = `value-body ${probe.kind}`
    body.onscroll = null
    if (probe.working) {
      body.replaceChildren(element('div', 'value-note', 'Loading'))
      return async () => {}
    }
    if (probe.kind === 'table') {
      const columns = probe.columns ?? []
      return grid(body, probe.total, columns.length, (from, to) => columns.slice(from, to), async (rows, [from, to]) => {
        const reply = await read(path, { rows, columns: columns.slice(from, to) })
        const found = reply.kind === 'table' ? columns.slice(from, to).map(name => reply.table.getChild(name)) : []
        return (row, column) => found[column]?.get(row)
      }, false)
    }
    if (probe.kind === 'array') {
      const size = probe.size
      if (image && (size.length === 2 || size.length === 3)) return picture(body, path, size)
      // The grid shows the first two dimensions, at the first element of every other dimension.
      // TODO: choose the element of the other dimensions.
      const rest = size.slice(2).map(() => [0, 1] as [number, number])
      return grid(body, size[0] ?? 0, size[1] ?? 1, (from, to) => Array.from({ length: to - from }, (_, n) => String(from + n + 1)), async (rows, columns) => {
        const reply = await read(path, { ranges: [rows, ...(size.length > 1 ? [columns] : []), ...rest] })
        if (reply.kind !== 'array') return () => undefined
        const height = reply.shape[0]
        const element = reply.json ? (value: unknown) => JSON.parse(String(value)) : (value: unknown) => value
        return (row, column) => element(reply.values[row + column * height])
      }, true)
    }
    if (probe.kind === 'text') {
      // The text is read in pieces: the next piece follows when the end of the last one scrolls into sight.
      const text = element('pre', 'value-text')
      body.replaceChildren(text)
      let end = 0
      let reading = false
      const more = async () => {
        if (reading || end >= probe.total || body.scrollTop + 2 * body.clientHeight < body.scrollHeight) return
        reading = true
        const reply = await read(path, { range: [end, end + TEXT] })
        if (reply.kind === 'text') {
          text.append(reply.text)
          end = reply.range[1] > end ? reply.range[1] : probe.total
        }
        reading = false
        more()
      }
      body.onscroll = more
      return more
    }
    if (probe.kind === 'bytes') {
      // TODO: the bytes after the first BYTES.
      return async () => {
        const reply = await read(path, { range: [0, BYTES] })
        if (reply.kind !== 'bytes') return
        const lines = []
        for (let at = 0; at < reply.bytes.length; at += 16)
          lines.push(at.toString(16).padStart(8, '0') + '  ' + [...reply.bytes.subarray(at, at + 16)].map(byte => byte.toString(16).padStart(2, '0')).join(' '))
        body.replaceChildren(element('pre', 'value-text', lines.join('\n')), element('div', 'value-note', `${reply.total} bytes`))
      }
    }
    if (probe.kind === 'failure') {
      body.className = 'value-body failed'
      body.replaceChildren(element('pre', 'value-text', probe.message))
      return async () => {}
    }
    if (probe.kind === 'scalar') {
      const shownValue = cell(probe.value)
      shownValue.classList.add('value-scalar')
      body.replaceChildren(shownValue)
      return async () => {}
    }
    if (probe.kind !== 'structure') return async () => {}
    // A value that Julia shows as an image or as a page shows that way; a value without fields shows as text.
    const types = probe.representations ?? []
    const mime = ['image/png', 'image/svg+xml', 'text/html'].find(type => types.includes(type)) ?? (probe.total === 0 ? 'text/plain' : undefined)
    if (mime) {
      return async () => {
        const reply = await read(path, { mime })
        if (reply.kind !== 'representation') return
        if (mime.startsWith('image/')) {
          const picture = document.createElement('img')
          picture.src = URL.createObjectURL(new Blob([reply.bytes as BlobPart], { type: mime }))
          picture.onload = () => URL.revokeObjectURL(picture.src)
          body.replaceChildren(picture)
        } else if (mime === 'text/html') {
          // The page runs no script and reaches nothing of the client.
          const frame = document.createElement('iframe')
          frame.sandbox.add('allow-same-origin')
          frame.srcdoc = new TextDecoder().decode(reply.bytes)
          body.replaceChildren(frame)
        } else body.replaceChildren(element('pre', 'value-text', new TextDecoder().decode(reply.bytes)))
      }
    }
    // The fields, one line for each. A field that holds more than a short value opens to that
    // value, under its line, and the state `expanded` of the view keeps which fields are open.
    // TODO: the fields after the first FIELDS.
    const list = element('div', 'value-fields')
    body.replaceChildren(list)
    const open = new Map<string, () => Promise<unknown>>()
    return async () => {
      const reply = await read(path, { fields: [0, FIELDS] })
      if (reply.kind !== 'structure') return
      const names = reply.fields.map(field => field.name).join('\n')
      if (list.dataset.names === names) return Promise.all([...open.values()].map(redraw => redraw()))
      list.dataset.names = names
      open.clear()
      list.replaceChildren(
        ...reply.fields.map(field => {
          const line = element('div', 'value-field')
          const inside = element('div', 'value-inside')
          const key = [...path, field.name].join('/')
          const short = field.value != null || field.kind === 'scalar'
          const twisty = element('button', 'value-twisty', short ? '' : '▸')
          const toggle = async (show: boolean) => {
            twisty.textContent = show ? '▾' : '▸'
            inside.hidden = !show
            open.delete(key)
            if (!show) return inside.replaceChildren()
            const below = element('div', 'value-body')
            inside.replaceChildren(below)
            const redraw = () => follow(below, [...path, field.name])
            open.set(key, redraw)
            await redraw()
          }
          inside.hidden = true
          line.append(twisty, element('span', 'value-name', field.name), element('span', short ? 'value-short' : 'value-summary', short ? String(field.value ?? '') : field.summary))
          if (!short) {
            line.onclick = () => {
              expanded = expanded.includes(key) ? expanded.filter(other => other !== key) : [...expanded, key]
              rt.write(view.state.expanded, expanded)
              toggle(expanded.includes(key))
            }
            if (expanded.includes(key)) toggle(true)
          }
          const entry = element('div', 'value-entry')
          entry.append(line, inside)
          return entry
        }),
      )
    }
  }

  // Draw the value at `path` in `body`, and return what a read of no part of it says. The value is
  // drawn anew only when its kind, type or size changed: a table that scrolls keeps its place
  // when another row arrives.
  const drawn = new WeakMap<HTMLElement, { signature: string; redraw: () => Promise<unknown> }>()
  const follow = async (body: HTMLElement, path: string[]): Promise<Reply | undefined> => {
    let probe: Reply
    try {
      probe = await read(path, NOTHING)
    } catch (error) {
      drawn.delete(body)
      body.className = 'value-body failed'
      body.replaceChildren(element('pre', 'value-text', String((error as Error).message)))
      return
    }
    const { revision: _, ...described } = probe as Reply & Record<string, unknown>
    const signature = JSON.stringify({ ...described, image, table: undefined, values: undefined })
    if (drawn.get(body)?.signature !== signature) drawn.set(body, { signature, redraw: draw(body, path, probe) })
    await drawn.get(body)!.redraw()
    return probe
  }

  // One section for each item: its label and the type of its data, then the data.
  const list = async () => {
    const reply = await rt.read(view.inputs.items, { rows: [0, ITEMS], columns: ['id', 'label'] })
    // The result of a computation that is no list of items is one value, which shows alone.
    const rows = reply.kind === 'items' ? reply.table.toArray().map(row => ({ id: String(row.id), label: String(row.label), path: [String(row.id), 'data'] })) : [{ id: '', label: '', path: [] }]
    if (rows.map(row => row.id).join('\n') !== shown.map(item => item.id).join('\n')) {
      el.classList.toggle('alone', rows.length === 1)
      shown = rows.map(row => {
        const section = element('section', 'value-item')
        const title = element('header', 'value-title')
        const type = element('span', 'value-type')
        const button = element('button', 'value-image', 'Image')
        const body = element('div', 'value-body')
        button.onclick = () => rt.write(view.state.image, (image = !image))
        title.append(element('span', 'value-label', row.label), type, button)
        section.append(title, body)
        const redraw = async () => {
          const probe = await follow(body, row.path)
          // The button shows for an array that can be an image, pressed while the arrays are images.
          type.textContent = probe?.working ? '' : (probe?.type ?? '')
          button.hidden = !(probe?.kind === 'array' && (probe.size.length === 2 || probe.size.length === 3))
          button.ariaPressed = String(image)
        }
        return { id: row.id, section, redraw }
      })
      el.replaceChildren(...shown.map(item => item.section))
      if (reply.kind === 'items' && reply.total > ITEMS) el.append(element('div', 'value-note', `${reply.total} items`))
      if (!rows.length) el.append(element('div', 'value-note', 'No items'))
    }
    await Promise.all(shown.map(item => item.redraw()))
  }

  // The state can also change in the host or in another window.
  rt.subscribe(view.state.image, async () => {
    image = Boolean(whole(await rt.read(view.state.image)))
    await Promise.all(shown.map(item => item.redraw()))
  })
  rt.read(view.state.expanded).then(reply => {
    expanded = (whole(reply) as string[] | null) ?? []
    rt.subscribe(view.inputs.items, list)
  })
})
