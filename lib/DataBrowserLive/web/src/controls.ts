// The controls that change a constant in the code, one for each kind of constant (see `code_constants` in Julia):
//
//     number   width = 9                  0 ────●──── 18  [− 9 +]     a slider, and a field with buttons for one step
//     interval inside = 0.5 .. 3          the slider and the field of a number, for each end
//     color    color = :crimson ■         a square, a strip for the hue and one for the opacity, and the colors with a name
//     date     DateTime(2026, 12, 20)     a calendar of the month, and fields for the time
//     choice   linestyle = :dash ┄        the values of the list, each with a sample
//
// A control calls `edit.try` for every value on the way, for the plot to follow, and `edit.save` for the one that the user keeps,
// which goes to the file.
//
// A constant of the kind `switch`, `true` or `false`, needs no control: a click changes it.

import { hexOf, slider, valueOf, write, writeColor, writeDate, written } from './constants'
import { element } from './data'
import { fuzzy } from './picker'

// The characters `first` to `last` of the text of its piece, counted from 1, the name that gets the constant, or '', and
// its value in a form that is the same for each way to write it.
export type Constant = { first: number; last: number; kind: 'number' | 'switch' | 'color' | 'choice' | 'date' | 'interval'; name: string; value: string }
// `sample` is what the line shows beside the new value: a color as `#dc143c`, or the sample of a choice.
export type Edit = { try(text: string, sample?: string): void; save(text: string, sample?: string): void }
// A value to choose, as it is written in the code, with a sample of it.
export type Choice = { text: string; sample: string }

/** The control of `constant`, whose text in the code is `text`. `choices` gives the values of a list. */
export function control(constant: Constant, text: string, edit: Edit, choices: (name: string) => Promise<Choice[]>): HTMLElement {
  const box = element('div', `control ${constant.kind}`)
  const back = Object.assign(document.createElement('button'), { className: 'back' })
  // A drawing stands in the middle of its button in every font, which the character ↺ does not.
  back.innerHTML = '<svg width="14" height="14" viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="1.4"><path d="M2.5 2v3.2h3.2M2.7 5.2A4.8 4.8 0 1 1 2.2 7.6"/></svg>'
  back.title = `Back to ${text}`
  back.disabled = true
  // The button brings the first value back, also into the parts of the control, which are made again.
  const watched: Edit = {
    try: (next, sample) => edit.try(next, sample),
    save: (next, sample) => {
      back.disabled = next === text
      edit.save(next, sample)
    },
  }
  const parts = () => {
    if (constant.kind === 'number') return numberParts(constant, text, watched)
    if (constant.kind === 'color') return colorParts(constant, text, watched, choices)
    if (constant.kind === 'interval') return intervalParts(constant, text, watched)
    if (constant.kind === 'date') return dateParts(constant, text, watched)
    return choiceParts(constant, text, watched, choices)
  }
  const show = () => box.replaceChildren(...parts(), back)
  back.onclick = () => {
    show()
    watched.save(text, constant.kind === 'color' ? constant.value : undefined)
  }
  show()
  return box
}

const input = (type: string, className: string, value = '') => Object.assign(document.createElement('input'), { type, className, value, spellcheck: false })
const between = (low: number, value: number, high: number) => Math.min(high, Math.max(low, value))

// ---- Numbers

function numberParts({ name }: Constant, text: string, edit: Edit): HTMLElement[] {
  const form = written(text)
  const range = input('range', 'slider')
  const field = input('text', 'field', text)
  const [low, high] = [element('span', 'end'), element('span', 'end')]
  const steps = element('span', 'steps')
  const more = element('button', 'step', '+')
  const fewer = element('button', 'step', '−')
  steps.append(fewer, field, more)
  field.inputMode = 'decimal'
  fewer.title = more.title = 'One step. With Shift ten steps, with Alt a tenth'
  // One step of the buttons and of the arrow keys changes the last digit of the number as it was written.
  const digit = (form.whole ? 1 : 10 ** -form.digits) * (form.power ? Number(`1e${form.power.slice(1)}`) : 1)
  let value = valueOf(text)
  let step = 1
  const end = (value: number) => write(value, { ...form, digits: 0 }, step).replace(/\.0+$/, '')
  const place = () => {
    const ends = slider(value, form.whole, name)
    step = ends.step
    // A slider takes only values of `step` from `min` on, so it gets the number of the step.
    range.min = String(Math.round(ends.low / step))
    range.max = String(Math.round(ends.high / step))
    range.value = String(Math.round(value / step))
    low.textContent = end(ends.low)
    high.textContent = end(ends.high)
  }
  const move = (next: number, by: number) => {
    value = next
    field.value = write(value, form, by)
    return field.value
  }
  const nudge = (event: { shiftKey: boolean; altKey: boolean }, direction: number) => {
    const by = digit * (event.shiftKey ? 10 : event.altKey && !form.whole ? 0.1 : 1)
    edit.save(move(value + direction * by, by))
    if (value / step < Number(range.min) || value / step > Number(range.max)) place()
    else range.value = String(Math.round(value / step))
  }
  range.oninput = () => edit.try(move(Number(range.value) * step, step))
  range.onchange = () => {
    edit.save(field.value)
    if (range.value === range.min || range.value === range.max) place()
  }
  fewer.onclick = event => nudge(event, -1)
  more.onclick = event => nudge(event, 1)
  field.onkeydown = event => {
    if (event.key !== 'ArrowUp' && event.key !== 'ArrowDown') return
    event.preventDefault()
    nudge(event, event.key === 'ArrowUp' ? 1 : -1)
  }
  // The field takes any code, such as `2pi`.
  field.onchange = () => {
    const typed = field.value.trim()
    if (!typed) return void (field.value = write(value, form, digit))
    edit.save(typed)
    if (Number.isFinite(valueOf(typed))) value = valueOf(typed)
    place()
  }
  place()
  return [low, range, high, steps]
}

// ---- Intervals

// A slider for each end. The code around the end that moves stays as it is.
function intervalParts(constant: Constant, text: string, edit: Edit): HTMLElement[] {
  const ends = text.split('..').map(end => end.trim())
  return ends.flatMap((end, i) => {
    const whole = (end: string) => ends.map((other, j) => (i === j ? end : other)).join(' .. ')
    return numberParts(constant, end, {
      try: end => edit.try(whole(end)),
      save: end => {
        ends[i] = end
        edit.save(whole(end))
      },
    })
  })
}

// ---- Colors

type Color = { hue: number; saturation: number; value: number; opacity: number }
function fromHex(hex: string): Color {
  const [red, green, blue, opacity] = [1, 3, 5, 7].map(i => parseInt(hex.slice(i, i + 2) || 'ff', 16) / 255)
  const [most, least] = [Math.max(red, green, blue), Math.min(red, green, blue)]
  const spread = most - least
  const sector = !spread ? 0 : most === red ? (green - blue) / spread : most === green ? 2 + (blue - red) / spread : 4 + (red - green) / spread
  return { hue: (sector * 60 + 360) % 360, saturation: most && spread / most, value: most, opacity }
}
// The red, green and blue of a color, each from 0 to 1.
function mixed({ hue, saturation, value }: Color): number[] {
  return [5, 3, 1].map(n => {
    const k = (n + hue / 60) % 6
    return value - value * saturation * Math.max(0, Math.min(k, 4 - k, 1))
  })
}

// The colors to choose with one click: those that Makie gives to the lines of an axis in turn, and common names.
const CYCLE = ['#0072b2', '#e69f00', '#009e73', '#cc79a7', '#56b4e9', '#d55e00', '#f0e442']
const COMMON = ['black', 'gray', 'white', 'crimson', 'tomato', 'orange', 'gold', 'olive', 'seagreen', 'teal', 'steelblue', 'dodgerblue', 'navy', 'purple', 'orchid']

// Call `moved` with the place of the pointer in `area`, from 0 to 1 in each direction, while the user drags in it, and `done` at the end.
function drags(area: HTMLElement, moved: (x: number, y: number) => void, done: () => void) {
  area.onpointerdown = event => {
    event.preventDefault()
    area.setPointerCapture(event.pointerId)
    const move = (event: PointerEvent) => {
      const { left, top, width, height } = area.getBoundingClientRect()
      moved(between(0, (event.clientX - left) / width, 1), between(0, (event.clientY - top) / height, 1))
    }
    move(event)
    area.onpointermove = move
    area.onpointerup = area.onpointercancel = () => {
      area.onpointermove = area.onpointerup = area.onpointercancel = null
      done()
    }
  }
}

function colorParts(constant: Constant, text: string, edit: Edit, choices: (name: string) => Promise<Choice[]>): HTMLElement[] {
  let color = fromHex(constant.value)
  let name = text.match(/:\w+/)?.[0] ?? ''
  const [square, hue, opacity] = ['square', 'strip hue', 'strip opacity'].map(className => element('div', className))
  const right = element('div', 'colors')
  const swatches = element('div', 'swatches')
  const field = input('text', 'field')
  field.title = 'A name, such as crimson, or #dc143c'
  for (const area of [square, hue, opacity]) area.append(element('i', 'handle'))
  const place = () => {
    const css = hexOf(mixed(color))
    square.style.setProperty('--hue', String(color.hue))
    opacity.style.setProperty('--color', css)
    Object.assign((square.firstChild as HTMLElement).style, { left: `${100 * color.saturation}%`, top: `${100 - 100 * color.value}%`, background: css })
    Object.assign((hue.firstChild as HTMLElement).style, { left: `${color.hue / 3.6}%` })
    Object.assign((opacity.firstChild as HTMLElement).style, { left: `${100 * color.opacity}%` })
    if (document.activeElement !== field) field.value = name ? name.slice(1) : css
  }
  const current = () => writeColor(text, mixed(color), color.opacity, name)
  const move = (part: Partial<Color>, keepsName = false) => {
    color = { ...color, ...part }
    if (!keepsName) name = ''
    place()
    edit.try(current(), hexOf(mixed(color)))
  }
  const save = () => edit.save(current(), hexOf(mixed(color)))
  drags(square, (x, y) => move({ saturation: x, value: 1 - y }), save)
  drags(hue, x => move({ hue: Math.min(359.9, 360 * x) }), save)
  drags(opacity, x => move({ opacity: Math.round(100 * x) / 100 }, true), save)
  const chosen = (sample: string, named = '') => {
    color = { ...fromHex(sample), opacity: color.opacity }
    name = named
  }
  const swatch = (sample: string, named = '') => {
    const button = element('button', 'swatch')
    button.style.background = sample
    button.title = named ? named.slice(1) : sample
    button.onclick = () => {
      chosen(sample, named)
      place()
      save()
    }
    return button
  }
  swatches.append(...CYCLE.map(sample => swatch(sample)))
  choices('color').then(named => {
    const samples = new Map(named.map(choice => [choice.text, choice.sample]))
    swatches.append(...COMMON.flatMap(name => (samples.has(`:${name}`) ? [swatch(samples.get(`:${name}`)!, `:${name}`)] : [])))
    // The field completes the names that the browser shows below it.
    const list = document.createElement('datalist')
    list.id = `names-${Math.random().toString(36).slice(2)}`
    list.append(...named.map(choice => Object.assign(document.createElement('option'), { value: choice.text.replace(/^:/, '') })))
    right.append(list)
    field.setAttribute('list', list.id)
    field.onchange = () => {
      const typed = field.value.trim().replace(/^:/, '')
      const sample = samples.get(`:${typed}`) ?? (/^#[0-9a-f]{6}$/i.test(typed) ? typed : undefined)
      field.classList.toggle('failed', !sample)
      if (!sample) return
      chosen(sample, samples.has(`:${typed}`) ? `:${typed}` : '')
      place()
      save()
    }
  })
  right.append(hue, opacity, field, swatches)
  place()
  return [square, right]
}

// ---- Dates and times

const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December']
const DAY = 24 * 3600 * 1000

function dateParts({ value }: Constant, text: string, edit: Edit): HTMLElement[] {
  const [has, hasTime] = [/^(Dates\.)?Date/.test(text), !/^(Dates\.)?Date\(/.test(text)]
  let time = Date.parse(has ? (value.includes('T') ? `${value}Z` : `${value}T00:00:00Z`) : `2000-01-01T${value}Z`)
  const parts: HTMLElement[] = []
  const save = () => edit.save(writeDate(text, time))
  if (has) {
    const calendar = element('div', 'calendar')
    let month = new Date(time)
    const draw = () => {
      const [year, at] = [month.getUTCFullYear(), month.getUTCMonth()]
      const turn = (label: string, title: string, by: number) => {
        const button = element('button', 'turn', label)
        button.title = title
        button.onclick = () => {
          month = new Date(Date.UTC(year, at + by, 1))
          draw()
        }
        return button
      }
      const first = Date.UTC(year, at, 1)
      // The week starts on Monday.
      const start = first - ((new Date(first).getUTCDay() + 6) % 7) * DAY
      const weeks = Math.ceil((Date.UTC(year, at + 1, 1) - start) / (7 * DAY))
      const days = Array.from({ length: 7 * weeks }, (_, i) => {
        const day = new Date(start + i * DAY)
        const button = element('button', 'day', String(day.getUTCDate()))
        button.classList.toggle('other', day.getUTCMonth() !== at)
        button.classList.toggle('chosen', Math.floor(time / DAY) === Math.floor(day.getTime() / DAY))
        button.onclick = () => {
          time = day.getTime() + (((time % DAY) + DAY) % DAY)
          month = day
          draw()
          save()
        }
        return button
      })
      const head = element('div', 'month')
      head.append(turn('«', 'Previous year', -12), turn('‹', 'Previous month', -1), element('span', '', `${MONTHS[at]} ${year}`), turn('›', 'Next month', 1), turn('»', 'Next year', 12))
      calendar.replaceChildren(head, ...['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'].map(day => element('span', 'weekday', day)), ...days)
    }
    draw()
    parts.push(calendar)
  }
  if (hasTime) {
    const clock = element('div', 'clock')
    const units: [string, number, number][] = [['Hour', 3600e3, 24], ['Minute', 60e3, 60], ['Second', 1e3, 60]]
    const fields = units.map(([title, size, count]) => {
      const field = input('text', 'field')
      const now = () => Math.floor((((time % DAY) + DAY) % DAY) / size) % count
      const set = (next: number) => {
        time += (((next % count) + count) % count - now()) * size
        field.value = String(now()).padStart(2, '0')
        save()
      }
      field.title = `${title}. The arrow keys change it`
      field.inputMode = 'numeric'
      field.value = String(now()).padStart(2, '0')
      field.onfocus = () => field.select()
      field.onchange = () => set(Number.isInteger(Number(field.value)) ? Number(field.value) : now())
      field.onkeydown = event => {
        if (event.key !== 'ArrowUp' && event.key !== 'ArrowDown') return
        event.preventDefault()
        set(now() + (event.key === 'ArrowUp' ? 1 : -1))
      }
      return field
    })
    clock.append(fields[0], ':', fields[1], ':', fields[2])
    parts.push(clock)
  }
  return parts
}

// ---- Choices

// What `sample` shows: the colors of a colormap, the dashes and gaps of a line, or a character such as ★.
export function sampleOf(sample: string): HTMLElement {
  const shown = element('span', 'sample')
  if (sample.startsWith('#')) {
    shown.classList.add('gradient')
    shown.style.background = `linear-gradient(to right, ${sample.split(' ').join(', ')})`
  } else if (/^[\d ]*$/.test(sample)) {
    const dashes = sample && sample.split(' ').map(length => 2 * Number(length)).join(' ')
    shown.innerHTML = `<svg width="48" height="8"><line x1="0" y1="4" x2="48" y2="4" stroke="currentColor" stroke-width="2" stroke-dasharray="${dashes}"/></svg>`
  } else shown.textContent = sample
  return shown
}

function choiceParts(constant: Constant, text: string, edit: Edit, choices: (name: string) => Promise<Choice[]>): HTMLElement[] {
  const panel = element('div', 'panel')
  const filter = input('text', 'field filter')
  const list = element('div', 'choices')
  filter.hidden = true
  let kept: Choice = { text, sample: '' }
  choices(constant.value).then(all => {
    filter.hidden = all.length <= 20
    // The list shows a few of its rows at a time, so the field says how many values there are.
    filter.placeholder = `Filter ${all.length} ${constant.value}s`
    // A line without dashes is a sample too.
    const sampled = all.some(choice => choice.sample)
    list.classList.toggle('sampled', sampled)
    kept = all.find(choice => choice.text === text) ?? kept
    const buttons = all.map(choice => {
      const button = element('button', 'choice')
      button.append(...(sampled ? [sampleOf(choice.sample)] : []), choice.text.replace(/^:/, ''))
      button.classList.toggle('chosen', choice === kept)
      // The plot shows the value under the pointer. A finger has no such place.
      button.onpointerenter = event => event.pointerType === 'mouse' && edit.try(choice.text, choice.sample)
      button.onclick = () => {
        kept = choice
        for (const other of buttons) other.classList.toggle('chosen', other === button)
        edit.save(kept.text, kept.sample)
      }
      return button
    })
    list.append(...buttons)
    list.onpointerleave = event => event.pointerType === 'mouse' && edit.try(kept.text, kept.sample)
    filter.oninput = () => all.forEach((choice, i) => (buttons[i].hidden = !fuzzy(filter.value, choice.text)))
    // `block: 'nearest'` would scroll the code too.
    const chosen = buttons.find(button => button.classList.contains('chosen'))
    const below = chosen ? chosen.offsetTop + chosen.offsetHeight - list.offsetTop - list.clientHeight : 0
    if (below > 0) list.scrollTop = below + 40
  })
  panel.append(filter, list)
  return [panel]
}
