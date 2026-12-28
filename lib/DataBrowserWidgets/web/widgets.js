// The widgets of DataBrowserWidgets: a mod with one renderer for each view type of the package. The code view opens them below a line of code:
//
//     NumberView     width = 9                  0 ────●──── 18  [− 9 +]     a slider, and a field with buttons for one step
//     IntervalView   inside = 0.5 .. 3          the widget of a number, for each end
//     ColorView      color = :crimson ■         a square, a strip for the hue and one for the opacity, and the colors with a name
//     DateView       DateTime(2026, 12, 20)     a calendar of the month, and fields for the time
//     ChoiceView     linestyle = :dash ┄        the values of the list, each with a sample
//     FailedView     Pulse(-1, 0.8)             the error of the method of `widget`
//
// A widget changes its view with `view.write`, as every renderer does. While a finger or a mouse button is down, the code view only tries the new value, and
// it saves the last one when the user lets go. The states of these views are text, since `1.50e-9` and `RGBf(1, 0, 0)` keep their form.
const element = (tag, className, text = '') => Object.assign(document.createElement(tag), { className, textContent: text })

const input = (type, className, value = '') => Object.assign(document.createElement('input'), { type, className, value, spellcheck: false })

const between = (low, value, high) => Math.min(high, Math.max(low, value))

// ---- Numbers
// The widget of the number whose text is the state `field` of `view`.
function number(el, view, field) {
  el.classList.add('widget', 'number')
  const name = view.state.name ?? ''
  const text = view.state[field]
  const save = text => view.write({ [field]: text })
  const form = written(text)
  const range = input('range', 'slider')
  const entry = input('text', 'field', text)
  const [low, high] = [element('span', 'end'), element('span', 'end')]
  const steps = element('span', 'steps')
  const more = element('button', 'step', '+')
  const fewer = element('button', 'step', '−')
  steps.append(fewer, entry, more)
  entry.inputMode = 'decimal'
  fewer.title = more.title = 'One step. With Shift ten steps, with Alt a tenth'
  // One step of the buttons and of the arrow keys changes the last digit of the number as it was written.
  const digit = (form.whole ? 1 : 10 ** -form.digits) * (form.power ? Number(`1e${form.power.slice(1)}`) : 1)
  let value = valueOf(text)
  let step = 1
  const end = value => write(value, { ...form, digits: 0 }, step).replace(/\.0+$/, '')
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
  const move = (next, by) => {
    value = next
    entry.value = write(value, form, by)
    return entry.value
  }
  const nudge = (event, direction) => {
    const by = digit * (event.shiftKey ? 10 : event.altKey && !form.whole ? 0.1 : 1)
    save(move(value + direction * by, by))
    if (value / step < Number(range.min) || value / step > Number(range.max)) place()
    else range.value = String(Math.round(value / step))
  }
  range.oninput = () => save(move(Number(range.value) * step, step))
  range.onchange = () => {
    if (range.value === range.min || range.value === range.max) place()
  }
  fewer.onclick = event => nudge(event, -1)
  more.onclick = event => nudge(event, 1)
  entry.onkeydown = event => {
    if (event.key !== 'ArrowUp' && event.key !== 'ArrowDown') return
    event.preventDefault()
    nudge(event, event.key === 'ArrowUp' ? 1 : -1)
  }
  // The field takes any code, such as `2pi`.
  entry.onchange = () => {
    const typed = entry.value.trim()
    if (!typed) return void (entry.value = write(value, form, digit))
    save(typed)
    if (Number.isFinite(valueOf(typed))) value = valueOf(typed)
    place()
  }
  view.follow([field], () => {
    if (view.state[field] === entry.value || !Number.isFinite(valueOf(view.state[field]))) return
    value = valueOf(view.state[field])
    entry.value = view.state[field]
    place()
  })
  place()
  el.append(low, range, high, steps)
}

// ---- Intervals
function interval(el, rt, view) {
  el.classList.add('widget', 'interval')
  for (const field of ['low', 'high']) number(el.appendChild(element('div', '')), view, field)
}

// ---- Colors
function fromHex(hex) {
  const [red, green, blue, opacity] = [1, 3, 5, 7].map(i => parseInt(hex.slice(i, i + 2) || 'ff', 16) / 255)
  const [most, least] = [Math.max(red, green, blue), Math.min(red, green, blue)]
  const spread = most - least
  const sector = !spread ? 0 : most === red ? (green - blue) / spread : most === green ? 2 + (blue - red) / spread : 4 + (red - green) / spread
  return { hue: (sector * 60 + 360) % 360, saturation: most && spread / most, value: most, opacity }
}
// The red, green and blue of a color, each from 0 to 1.
function mixed({ hue, saturation, value }) {
  return [5, 3, 1].map(n => {
    const k = (n + hue / 60) % 6
    return value - value * saturation * Math.max(0, Math.min(k, 4 - k, 1))
  })
}
// The colors to choose with one click: those that Makie gives to the lines of an axis in turn, and common names.
const CYCLE = ['#0072b2', '#e69f00', '#009e73', '#cc79a7', '#56b4e9', '#d55e00', '#f0e442']

const COMMON = [
  'black',
  'gray',
  'white',
  'crimson',
  'tomato',
  'orange',
  'gold',
  'olive',
  'seagreen',
  'teal',
  'steelblue',
  'dodgerblue',
  'navy',
  'purple',
  'orchid',
]
// Call `moved` with the place of the pointer in `area`, from 0 to 1 in each direction, while the user drags in it. The code view saves the last
// value at the end of the drag.
function drags(area, moved) {
  area.onpointerdown = event => {
    event.preventDefault()
    area.setPointerCapture(event.pointerId)
    const move = event => {
      const { left, top, width, height } = area.getBoundingClientRect()
      moved(between(0, (event.clientX - left) / width, 1), between(0, (event.clientY - top) / height, 1))
    }
    move(event)
    area.onpointermove = move
    area.onpointerup = area.onpointercancel = () => {
      area.onpointermove = area.onpointerup = area.onpointercancel = null
    }
  }
}

function color(el, rt, view) {
  el.classList.add('widget', 'color')
  const { text } = view.state
  let color = fromHex(view.state.color)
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
    Object.assign(square.firstChild.style, { left: `${100 * color.saturation}%`, top: `${100 - 100 * color.value}%`, background: css })
    Object.assign(hue.firstChild.style, { left: `${color.hue / 3.6}%` })
    Object.assign(opacity.firstChild.style, { left: `${100 * color.opacity}%` })
    if (document.activeElement !== field) field.value = name ? name.slice(1) : css
  }
  const current = () => writeColor(text, mixed(color), color.opacity, name)
  const move = (part, keepsName = false) => {
    color = { ...color, ...part }
    if (!keepsName) name = ''
    place()
    save()
  }
  const save = () => view.write({ text: current(), color: hexOf([...mixed(color), color.opacity]) })
  drags(square, (x, y) => move({ saturation: x, value: 1 - y }))
  drags(hue, x => move({ hue: Math.min(359.9, 360 * x) }))
  drags(opacity, x => move({ opacity: Math.round(100 * x) / 100 }, true))
  const chosen = (sample, named = '') => {
    color = { ...fromHex(sample), opacity: color.opacity }
    name = named
  }
  const swatch = (sample, named = '') => {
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
  list(rt, view).then(named => {
    const samples = new Map(named.map(choice => [choice.text, choice.sample]))
    swatches.append(...COMMON.flatMap(name => (samples.has(`:${name}`) ? [swatch(samples.get(`:${name}`), `:${name}`)] : [])))
    // The field completes the names that the browser shows below it.
    const names = document.createElement('datalist')
    names.id = `names-${Math.random().toString(36).slice(2)}`
    names.append(...named.map(choice => Object.assign(document.createElement('option'), { value: choice.text.replace(/^:/, '') })))
    right.append(names)
    field.setAttribute('list', names.id)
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

function date(el, rt, view) {
  el.classList.add('widget', 'date')
  const { text, value } = view.state
  const [has, hasTime] = [/^(\w+\.)*Date(Time)?\(/.test(text), !/^(\w+\.)*Date\(/.test(text)]
  let time = Date.parse(has ? (value.includes('T') ? `${value}Z` : `${value}T00:00:00Z`) : `2000-01-01T${value}Z`)
  const parts = []
  const save = () => view.write({ text: writeDate(text, time), value: isoDate(text, time) })
  if (has) {
    const calendar = element('div', 'calendar')
    let month = new Date(time)
    const draw = () => {
      const [year, at] = [month.getUTCFullYear(), month.getUTCMonth()]
      const turn = (label, title, by) => {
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
      head.append(
        turn('«', 'Previous year', -12),
        turn('‹', 'Previous month', -1),
        element('span', '', `${MONTHS[at]} ${year}`),
        turn('›', 'Next month', 1),
        turn('»', 'Next year', 12),
      )
      calendar.replaceChildren(head, ...['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'].map(day => element('span', 'weekday', day)), ...days)
    }
    draw()
    parts.push(calendar)
  }
  if (hasTime) {
    const clock = element('div', 'clock')
    const units = [
      ['Hour', 3600e3, 24],
      ['Minute', 60e3, 60],
      ['Second', 1e3, 60],
    ]
    const fields = units.map(([title, size, count]) => {
      const field = input('text', 'field')
      const now = () => Math.floor((((time % DAY) + DAY) % DAY) / size) % count
      const set = next => {
        time += ((((next % count) + count) % count) - now()) * size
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
// The output of `view`, a list: each entry with its text, such as `:dash`, and its sample.
const list = async (rt, view) => (await rt.read(view.output)).output
// What `sample` shows: the colors of a colormap, the dashes and gaps of a line, or a character such as ★.
function sampleOf(sample) {
  const shown = element('span', 'sample')
  if (sample.startsWith('#')) {
    shown.classList.add('gradient')
    shown.style.background = `linear-gradient(to right, ${sample.split(' ').join(', ')})`
  } else if (/^[\d ]*$/.test(sample)) {
    const dashes =
      sample &&
      sample
        .split(' ')
        .map(length => 2 * Number(length))
        .join(' ')
    shown.innerHTML = `<svg width="48" height="8"><line x1="0" y1="4" x2="48" y2="4" stroke="currentColor" stroke-width="2" stroke-dasharray="${dashes}"/></svg>`
  } else shown.textContent = sample
  return shown
}

function choice(el, rt, view) {
  el.classList.add('widget', 'choice')
  const { text } = view.state
  const panel = element('div', 'panel')
  const filter = input('text', 'field filter')
  const rows = element('div', 'choices')
  filter.hidden = true
  let kept = text
  list(rt, view).then(all => {
    filter.hidden = all.length <= 20
    // The list shows a few of its rows at a time, so the field says how many values there are.
    filter.placeholder = `Filter ${all.length} ${view.state.list}s`
    // A line without dashes is a sample too.
    const sampled = all.some(choice => choice.sample)
    rows.classList.toggle('sampled', sampled)
    const buttons = all.map(choice => {
      const button = element('button', 'choice')
      button.append(...(sampled ? [sampleOf(choice.sample)] : []), choice.text.replace(/^:/, ''))
      button.classList.toggle('chosen', choice.text === kept)
      // The plot shows the value under the pointer. A finger has no such place.
      button.onpointerenter = event => event.pointerType === 'mouse' && view.write({ text: choice.text }, { trial: true })
      button.onclick = () => {
        kept = choice.text
        for (const other of buttons) other.classList.toggle('chosen', other === button)
        view.write({ text: kept })
      }
      return button
    })
    rows.append(...buttons)
    rows.onpointerleave = event => event.pointerType === 'mouse' && view.write({ text: kept }, { trial: true })
    filter.oninput = () => all.forEach((choice, i) => (buttons[i].hidden = !matches(filter.value, choice.text)))
    // `block: 'nearest'` would scroll the code too.
    const chosen = buttons.find(button => button.classList.contains('chosen'))
    const below = chosen ? chosen.offsetTop + chosen.offsetHeight - rows.offsetTop - rows.clientHeight : 0
    if (below > 0) rows.scrollTop = below + 40
  })
  panel.append(filter, rows)
  el.append(panel)
}
// Whether `text` has all letters of `query`, in their order.
const matches = (query, text) => {
  let at = -1
  return [...query.toLowerCase().replace(/\s/g, '')].every(letter => (at = text.toLowerCase().indexOf(letter, at + 1)) >= 0)
}

// ---- The text of a value, in the form that the code has
function written(text) {
  const [, digits = '', power = ''] = text.match(/^-?[\d_]*(?:\.(\d*))?([ef][+-]?\d+)?$/) ?? []
  return { digits: digits.length, power, whole: !text.includes('.') && !power, grouped: text.includes('_') }
}

const valueOf = text => Number(text.replaceAll('_', '').replace('f', 'e'))
/** Write `value` as `form` says, with more digits after the point if `step` needs them. */

function write(value, form, step) {
  const scale = form.power ? Number(`1e${form.power.slice(1)}`) : 1
  const needed = Math.max(0, -Math.floor(Math.log10(step / scale) + 1e-9))
  if (form.whole && !needed) {
    const digits = String(Math.round(value))
    return form.grouped ? digits.replace(/\B(?=(\d{3})+$)/g, '_') : digits
  }
  let text = (value / scale).toFixed(Math.min(12, Math.max(needed, form.digits)))
  // `0.50` needs no last zero, unless the user wrote it.
  while (text.includes('.') && text.endsWith('0') && text.length - text.indexOf('.') - 1 > Math.max(1, form.digits)) text = text.slice(0, -1)
  return (text.includes('.') || form.power ? text : `${text}.0`) + form.power
}
/**
 * The ends and the step of a slider for `value`. The code says nothing about the values that make sense, so the slider goes
 * from 0 to twice the value, and the opacity from 0 to 1. When the user lets go at an end, the slider gets new ends.
 */

function slider(value, whole, name) {
  const reach = Math.abs(value) || (whole ? 5 : 0.5)
  let [low, high] = value > 0 ? [0, 2 * reach] : value < 0 ? [-2 * reach, 0] : [-reach, reach]
  if (whole && value > 0) high = Math.max(10, high)
  if (whole && value < 0) low = Math.min(-10, low)
  if (/alpha|opacity/i.test(name) && value >= 0 && value <= 1) [low, high] = [0, 1]
  const step = 10 ** Math.floor(Math.log10((high - low) / 100) + 1e-9)
  return { low, high, step: whole ? Math.max(1, step) : step }
}
/** The color whose red, green and blue, each from 0 to 1, are `parts`, such as `#dc143c`. */

const hexOf = parts =>
  '#' +
  parts
    .map(part =>
      Math.round(part * 255)
        .toString(16)
        .padStart(2, '0'),
    )
    .join('')

const short = (value, digits) => String(Number(value.toFixed(digits)))
/** Write a color in the form of `text`. `name` is the text of a color with a name, such as `:crimson`. */

function writeColor(text, parts, opacity, name = '') {
  // The type as the code has it, such as `RGBf` or `Makie.RGBf`.
  const call = text.match(/^([\w.]+)\(/)?.[1]
  const takesOpacity = /A\w*$/.test(call?.split('.').at(-1) ?? '')
  const clear = opacity < 0.995
  if (call)
    return `${clear && !takesOpacity ? call.replace(/(RGB|BGR)(?=\w*$)/, '$1A') : call}(${[...parts, ...(clear || takesOpacity ? [opacity] : [])].map(part => short(part, 3)).join(', ')})`
  if (text.startsWith('colorant')) return `colorant"${hexOf(clear ? [...parts, opacity] : parts)}"`
  const plain = name || `"${hexOf(parts)}"`
  return clear ? `(${plain}, ${short(opacity, 2)})` : plain
}
/** The date `time`, in milliseconds since 1970, as ISO 8601 has it. The type in `text`, such as `Date`, says whether it has a day, a time or both. */

function isoDate(text, time) {
  const [, type] = text.match(/^(?:\w+\.)*(DateTime|Date|Time)\(/)
  const iso = new Date(time).toISOString().slice(0, 23)
  return type === 'Date' ? iso.slice(0, 10) : (type === 'Time' ? iso.slice(11) : iso).replace(/\.000$/, '')
}
/** Write the date `time`, in milliseconds since 1970, in the form of `text`, such as `DateTime(2026, 12, 20)` or `Date("2026-12-20")`. */

function writeDate(text, time) {
  const [, start, type, given] = text.match(/^((?:\w+\.)*(DateTime|Date|Time)\()([^]*)\)$/)
  if (given.trim().startsWith('"')) return `${start}"${isoDate(text, time)}")`
  const parts = new Date(time).toISOString().slice(0, 23).split(/[-T:.]/).map(Number)
  const wanted = type === 'Date' ? parts.slice(0, 3) : type === 'Time' ? parts.slice(3) : parts
  // The parts at the end that are 0 stay away, unless the code has them.
  const least = Math.max(type === 'Time' ? 2 : 3, given.split(',').length)
  while (wanted.length > least && !wanted.at(-1)) wanted.pop()
  return `${start}${wanted.join(', ')})`
}

// ---- The styles, with the colors of DataBrowserLive
const STYLE = `
.widget {
  display: flex;
  align-items: center;
  gap: 6px;
  padding: 8px;
}

.widget .field {
  box-sizing: border-box;
  width: 84px;
  padding: 3px 6px;
  border: 1px solid var(--line);
  border-radius: 4px;
  font: 12px var(--mono);
  color: var(--text);
  background: var(--background);
}

.widget .field:focus {
  outline: 2px solid var(--accent);
  outline-offset: -1px;
}

.widget .field.failed {
  border-color: var(--error);
}

/* The widget of a number is one low row, since it is the one that opens most. An interval has two of them, also in the row. */
.widget.number {
  gap: 8px;
  padding: 4px 8px;
}

.widget.interval {
  gap: 8px;
  padding: 0;
}

/* The two numbers of an interval are widgets in a widget, which takes the space around them. */
.widget .widget {
  padding: 0;
}

.widget.interval > .widget {
  padding: 4px 0 4px 8px;
}

.widget .slider {
  width: min(180px, 30cqw);
  margin: 0;
  accent-color: var(--accent);
}

.widget .end {
  min-width: 28px;
  font: 11px var(--mono);
  color: var(--dim);
}

.widget .end:first-child {
  min-width: 12px;
  text-align: right;
}

/* The field of a number and its two buttons, in one frame. */
.widget .steps {
  display: flex;
  margin-left: 4px;
  border: 1px solid var(--line);
  border-radius: 5px;
  overflow: hidden;
}

.widget .steps:focus-within {
  border-color: var(--accent);
}

.widget .steps .field {
  width: 64px;
  padding: 2px 4px;
  border: 0;
  border-radius: 0;
  outline: 0;
  text-align: center;
}

.widget .steps .step {
  border-radius: 0;
}

.widget :is(.step, .turn) {
  width: 22px;
  height: 22px;
  border-radius: 4px;
  text-align: center;
  color: var(--dim);
}

.widget :is(.step, .turn, .day, .choice):hover {
  color: var(--text);
  background: var(--hover);
}

.widget:not(.number, .interval) {
  align-items: start;
}

.widget .square {
  position: relative;
  width: 150px;
  height: 118px;
  border-radius: 4px;
  touch-action: none;
  background: linear-gradient(to top, #000, transparent), linear-gradient(to right, #fff, hsl(var(--hue) 100% 50%));
}

.widget .strip {
  position: relative;
  height: 12px;
  border-radius: 6px;
  touch-action: none;
}

.widget .hue {
  background: linear-gradient(to right, #f00, #ff0, #0f0, #0ff, #00f, #f0f, #f00);
}

/* The squares behind a color that light goes through. */
.widget .opacity {
  background:
    linear-gradient(to right, transparent, var(--color)),
    repeating-conic-gradient(#bbb 0 25%, #fff 0 50%) 0 0 / 8px 8px;
}

.widget .handle {
  position: absolute;
  width: 10px;
  height: 10px;
  margin: -7px;
  border: 2px solid #fff;
  border-radius: 50%;
  box-shadow: 0 0 2px #000;
  pointer-events: none;
}

.widget .strip .handle {
  top: 6px;
}

.widget .colors {
  display: flex;
  flex-direction: column;
  gap: 8px;
  width: 172px;
}

.widget .swatches {
  display: grid;
  grid-template-columns: repeat(11, 1fr);
  gap: 4px;
}

.widget .swatch {
  height: 12px;
  border-radius: 3px;
  box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--text) 25%, transparent);
}

.widget .swatch:hover {
  outline: 2px solid var(--accent);
}

.widget .calendar {
  display: grid;
  grid-template-columns: repeat(7, 26px);
  text-align: center;
}

.widget .month {
  grid-column: 1 / -1;
  display: flex;
  align-items: center;
  margin-bottom: 4px;
}

.widget .month > span {
  flex: 1;
}

.widget .weekday {
  font-size: 11px;
  color: var(--dim);
}

.widget .day {
  height: 22px;
  line-height: 22px;
  border-radius: 4px;
}

.widget .day.other {
  color: var(--dim);
}

.widget :is(.day, .choice).chosen {
  background: var(--selected);
}

.widget .clock {
  align-self: start;
  padding: 30px 0 0 8px;
  font: 12px var(--mono);
}

.widget .clock:first-child {
  padding: 0;
}

.widget .clock .field {
  width: 32px;
  margin: 0 2px;
  text-align: center;
}

.widget.color {
  gap: 14px;
}

.widget .panel {
  display: grid;
  gap: 6px;
}

/* The values stand in columns of one width, as many as fit. */
.widget .choices {
  display: grid;
  grid-template-columns: repeat(auto-fill, minmax(150px, 1fr));
  grid-auto-rows: max-content;
  gap: 2px;
  width: min(500px, 100cqw - 124px);
  max-height: 220px;
  overflow: auto;
}

.widget .filter {
  width: 100%;
}

.widget button.choice {
  display: flex;
  align-items: center;
  gap: 6px;
  min-width: 0;
  padding: 3px 8px;
  border-radius: 4px;
  overflow: hidden;
  white-space: nowrap;
}

.widget .sample {
  flex: none;
}

.widget .sample.gradient {
  width: 64px;
  height: 12px;
  border-radius: 2px;
}

.phone .widget :is(.step, .turn, .day) {
  min-height: 44px;
  line-height: 44px;
}

.phone .widget .calendar {
  grid-template-columns: repeat(7, 40px);
}
`
document.getElementById('widgets-style')?.remove()
document.head.append(Object.assign(element('style', '', STYLE), { id: 'widgets-style' }))

export { slider, valueOf, write, writeColor, writeDate, written }
export default [
  { view: 'NumberView', render: (el, rt, view) => number(el, view, 'text') },
  { view: 'IntervalView', render: interval },
  { view: 'ColorView', render: color },
  { view: 'DateView', render: date },
  { view: 'ChoiceView', render: choice },
  { view: 'FailedView', render: (el, rt, view) => el.append(element('p', 'refused', view.state.message)) },
]
