// The widgets that change a constant in the code. A method of `widget` in Julia gives each constant the name of its widget (see
// lib/DataBrowserAPI/src/code_contract.jl):
//
//     number     width = 9                  0 ────●──── 18  [− 9 +]     a slider, and a field with buttons for one step
//     interval   inside = 0.5 .. 3          the widget of a number, for each end
//     color      color = :crimson ■         a square, a strip for the hue and one for the opacity, and the colors with a name
//     date       DateTime(2026, 12, 20)     a calendar of the month, and fields for the time
//     choice     linestyle = :dash ┄        the values of the list, each with a sample
//     switch     visible = true             a click in the code changes it, and inside another widget it is a check box
//
// A mod adds a widget with a name of its own, or takes the place of one of these (see mods.ts).

import { hexOf, slider, valueOf, write, writeColor, writeDate, written } from './constants'
import { element } from './data'
import { fuzzy } from './picker'

// A constant as the host gives it: its place, counted from 1 in the text of its piece, the name that gets it, or '', its widget and the
// value for it, and its parts, such as the numbers of `Pulse(2, 0.8)`.
export type Place = { first: number; last: number; name: string; widget: string; value: any; parts: Place[] }
// A value to choose, as it is written in the code, with a sample of it.
export type Choice = { text: string; sample: string }

/** A constant in the code, as its widget gets it. */
export type Constant = {
  /** The code of the constant now, such as `Pulse(2, 0.8)`. */
  readonly text: string
  /** The name that gets the constant, such as `pulse` in `pulse = Pulse(2, 0.8)`, or `''`. */
  name: string
  /** What the method of `widget` in Julia gives with the name of the widget, or null. */
  value: any
  /** The arguments of a call, or the elements of a tuple or a vector. A change of one changes `text` too. */
  parts: Constant[]
  /** Let the views run with `text` in the code, and leave the file as it is. A widget calls this for each value on the way. */
  try(text: string, sample?: string): void
  /** Write `text` into the file. `sample` is what the line shows after it: a color as `#dc143c`, or the sample of a choice. */
  save(text: string, sample?: string): void
  /** Call `f` after each change of `text`, also one by another widget. */
  follow(f: () => void): void
  /** Draw the widget of this constant into `el`: for the parts of a constant. */
  render(el: HTMLElement): void
  /** The symbols of the list with the name `list`. */
  choices(list: string): Promise<Choice[]>
}
export type Widget = (el: HTMLElement, constant: Constant) => void

/** What `change` does with a new text of a constant: `saves` tells whether it goes into the file. */
type Change = (text: string, saves: boolean, sample?: string) => void

// The constant at `place`, whose code is `text`. `change` gets each new text.
function constantOf(place: Place, text: string, choices: Constant['choices'], change: Change): Constant {
  const characters = [...text]
  const followers: (() => void)[] = []
  let now = text
  const changed = (next: string, saves: boolean, sample?: string) => {
    now = next
    for (const f of followers) f()
    change(next, saves, sample)
  }
  // The code between the parts, which stays as it is.
  const between: string[] = []
  let end = place.first
  for (const { first, last } of place.parts) {
    between.push(characters.slice(end - place.first, first - place.first).join(''))
    end = last + 1
  }
  between.push(characters.slice(end - place.first).join(''))
  const parts = place.parts.map(part =>
    constantOf(part, characters.slice(part.first - place.first, part.last - place.first + 1).join(''), choices, (_, saves) =>
      changed(between.map((code, i) => code + (parts[i]?.text ?? '')).join(''), saves)))
  const constant: Constant = {
    get text() {
      return now
    },
    name: place.name,
    value: place.value,
    parts,
    try: (text, sample) => changed(text, false, sample),
    save: (text, sample) => changed(text, true, sample),
    follow: f => followers.push(f),
    render: el => draw(el, place.widget, constant),
    choices,
  }
  return constant
}

function draw(el: HTMLElement, name: string, constant: Constant) {
  el.classList.add('widget', ...(name ? [name] : []))
  el.replaceChildren()
  try {
    widgets.get(name)?.(el, constant)
  } catch (error: any) {
    el.replaceChildren(element('p', 'refused', String(error.message ?? error)))
    reportError(error)
  }
}

/** The widget of the constant at `place`, whose code is `text`, with a button that brings `text` back. */
export function widget(place: Place, text: string, choices: Constant['choices'], change: Change): HTMLElement {
  const [box, body] = [element('div', 'with-back'), element('div', '')]
  const back = Object.assign(document.createElement('button'), { className: 'back' })
  // A drawing stands in the middle of its button in every font, which the character ↺ does not.
  back.innerHTML = '<svg width="14" height="14" viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="1.4"><path d="M2.5 2v3.2h3.2M2.7 5.2A4.8 4.8 0 1 1 2.2 7.6"/></svg>'
  back.title = `Back to ${text}`
  back.disabled = true
  // The widget is made again with the first value.
  const show = () =>
    constantOf(place, text, choices, (next, saves, sample) => {
      if (saves) back.disabled = next === text
      change(next, saves, sample)
    }).render(body)
  back.onclick = () => {
    show()
    back.disabled = true
    change(text, true, sampleFor(place))
  }
  show()
  box.append(body, back)
  return box
}
/** What the line shows after the constant at `place`. */
export const sampleFor = ({ widget, value }: Place): string => (widget === 'color' ? value.slice(0, 7) : widget === 'choice' ? value.sample : '')

const input = (type: string, className: string, value = '') => Object.assign(document.createElement('input'), { type, className, value, spellcheck: false })
const between = (low: number, value: number, high: number) => Math.min(high, Math.max(low, value))

// ---- Numbers

function number(el: HTMLElement, constant: Constant) {
  const { name, text } = constant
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
    constant.save(move(value + direction * by, by))
    if (value / step < Number(range.min) || value / step > Number(range.max)) place()
    else range.value = String(Math.round(value / step))
  }
  range.oninput = () => constant.try(move(Number(range.value) * step, step))
  range.onchange = () => {
    constant.save(field.value)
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
    constant.save(typed)
    if (Number.isFinite(valueOf(typed))) value = valueOf(typed)
    place()
  }
  // The widget around this one can change the number too.
  constant.follow(() => {
    if (constant.text === field.value || !Number.isFinite(valueOf(constant.text))) return
    value = valueOf(constant.text)
    field.value = constant.text
    place()
  })
  place()
  el.append(low, range, high, steps)
}

function toggle(el: HTMLElement, constant: Constant) {
  const box = input('checkbox', '')
  const show = () => (box.checked = constant.text === 'true')
  box.onchange = () => constant.save(String(box.checked))
  constant.follow(show)
  show()
  el.append(box)
}

// ---- Intervals

function interval(el: HTMLElement, { parts }: Constant) {
  for (const part of parts) {
    const end = element('div', '')
    part.render(end)
    el.append(end)
  }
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

function color(el: HTMLElement, constant: Constant) {
  const { text } = constant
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
    constant.try(current(), hexOf(mixed(color)))
  }
  const save = () => constant.save(current(), hexOf(mixed(color)))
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
  constant.choices('color').then(named => {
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
  el.append(square, right)
}

// ---- Dates and times

const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December']
const DAY = 24 * 3600 * 1000

function date(el: HTMLElement, constant: Constant) {
  const { text, value } = constant
  const [has, hasTime] = [/^(Dates\.)?Date/.test(text), !/^(Dates\.)?Date\(/.test(text)]
  let time = Date.parse(has ? (value.includes('T') ? `${value}Z` : `${value}T00:00:00Z`) : `2000-01-01T${value}Z`)
  const parts: HTMLElement[] = []
  const save = () => constant.save(writeDate(text, time))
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
  el.append(...parts)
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

function choice(el: HTMLElement, constant: Constant) {
  const { text } = constant
  const panel = element('div', 'panel')
  const filter = input('text', 'field filter')
  const list = element('div', 'choices')
  filter.hidden = true
  let kept: Choice = { text, sample: '' }
  constant.choices(constant.value.list).then(all => {
    filter.hidden = all.length <= 20
    // The list shows a few of its rows at a time, so the field says how many values there are.
    filter.placeholder = `Filter ${all.length} ${constant.value.list}s`
    // A line without dashes is a sample too.
    const sampled = all.some(choice => choice.sample)
    list.classList.toggle('sampled', sampled)
    kept = all.find(choice => choice.text === text) ?? kept
    const buttons = all.map(choice => {
      const button = element('button', 'choice')
      button.append(...(sampled ? [sampleOf(choice.sample)] : []), choice.text.replace(/^:/, ''))
      button.classList.toggle('chosen', choice === kept)
      // The plot shows the value under the pointer. A finger has no such place.
      button.onpointerenter = event => event.pointerType === 'mouse' && constant.try(choice.text, choice.sample)
      button.onclick = () => {
        kept = choice
        for (const other of buttons) other.classList.toggle('chosen', other === button)
        constant.save(kept.text, kept.sample)
      }
      return button
    })
    list.append(...buttons)
    list.onpointerleave = event => event.pointerType === 'mouse' && constant.try(kept.text, kept.sample)
    filter.oninput = () => all.forEach((choice, i) => (buttons[i].hidden = !fuzzy(filter.value, choice.text)))
    // `block: 'nearest'` would scroll the code too.
    const chosen = buttons.find(button => button.classList.contains('chosen'))
    const below = chosen ? chosen.offsetTop + chosen.offsetHeight - list.offsetTop - list.clientHeight : 0
    if (below > 0) list.scrollTop = below + 40
  })
  panel.append(filter, list)
  el.append(panel)
}

// The error of a method of `widget`.
const failed: Widget = (el, { value }) => el.append(element('p', 'refused', value))

/** The event that DataBrowserLive fires on `window` when a mod adds or removes a widget. */
export const WIDGETS_CHANGED = 'db-widgets-changed'

/** The function that draws each widget, by its name. */
export const widgets = new Map<string, Widget>(Object.entries({ number, switch: toggle, interval, color, date, choice, failed }))
