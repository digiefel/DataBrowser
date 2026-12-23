// The working pieces of the page. Each function gets the element that it fills, and knows nothing of the rest of the page.
// The text around a piece is in index.html.
import { scaleOf } from './fit.js'
import { frame } from './frame.js'
import { widen } from './zoom.js'
import { makePlot } from './plots.js'
import { PER_DAY, N, flatten, smooth } from './project.js'

/** Call `f` once, when `el` comes near the window for the first time. A negative `margin` waits until part of it shows. */
export const seen = (el, f, margin = '300px') =>
  new IntersectionObserver(
    (all, o) => {
      if (all.some(e => e.isIntersecting)) {
        o.disconnect()
        f()
      }
    },
    { rootMargin: margin }
  ).observe(el)

export const still = matchMedia('(prefers-reduced-motion: reduce)')
const wait = ms => new Promise(done => setTimeout(done, ms))

/* ---------- The script with two values that the visitor changes, and the stars that DataBrowser runs it on ---------- */
// After a change of the script, every star waits for a worker. There are 4 workers, as in Julia with 4 threads, and one of them
// takes only the star that is selected, so that one is ready first:
//
//     Star 04 (selected)  ▐██▌
//     Star 01             ▐████▌▐███▌ …
//     Star 02             ▐███▌▐█████▌ …
//     Star 03             ▐█████▌▐████▌ …
//
// The mark of a star is the one of the application: a ring while it waits or runs, and a dot when its result is ready. The times
// are longer than in the application, where the 12 stars take half a second together.
//
// The first function gives its result to the second one, and each has a plot:
//
//     brightness ──▶ remove_slow_changes(days) ──▶ fold(period)
//                               │                       │
//                               ▼                       ▼
//                       plot over 27 days       plot over one orbit
const WORKERS = 4,
  DAYS = [0.25, 0.5, 1, 2, 4, 8]

/** A number in the code that the visitor changes, with its two buttons, by dragging it sideways or with the arrow keys. The
    function `turn` gets the number of steps, and `drag` is the distance of one step, in pixels. */
const knob = (el, drag, turn) => {
  const [less, more] = el.querySelectorAll('button'),
    value = el.querySelector('output')
  less.onclick = () => turn(-1)
  more.onclick = () => turn(1)
  value.onpointerdown = e => {
    e.preventDefault()
    value.setPointerCapture(e.pointerId)
    let from = e.clientX
    value.onpointermove = e => {
      const steps = Math.trunc((e.clientX - from) / drag)
      if (!steps) return
      from += steps * drag
      turn(steps)
    }
  }
  value.onlostpointercapture = () => (value.onpointermove = null)
  return (text, first, last) => {
    value.textContent = text
    less.disabled = first
    more.disabled = last
  }
}

export function script(el, stars, selected) {
  const names = el.querySelector('.names'),
    [days, turns] = el.querySelectorAll('.step'),
    plots = el.querySelectorAll('canvas'),
    title = plots[0].previousElementSibling.firstChild
  const overTime = makePlot(plots[0], {
      x: [0, 27],
      y: [0.978, 1.006],
      xlabel: 'time',
      ylabel: [['brightness', '--dim'], ['flat', '--accent']]
    }),
    oneOrbit = makePlot(plots[1], { x: [0, 1], y: [0.98, 1.004], xlabel: 'phase', ylabel: [['flat', '--accent']] })
  const time = Float32Array.from({ length: N }, (_, i) => i / PER_DAY)
  const results = new Map(), // the newest result of each star
    waiting = new Set()
  let k = DAYS.indexOf(1),
    period = selected.period,
    change = 0, // counts the changes of the script, so that a result of an older script is thrown away
    running = 0,
    shown,
    frame,
    later

  names.innerHTML = stars.map(s => `<p role="option">${s.name}<i></i></p>`).join('')
  const mark = (star, state) => (names.children[star.n].lastChild.className = state)
  const fold = () => oneOrbit([{ x: time.map(t => (t / period) % 1), y: shown, color: '--accent' }])
  const draw = () => {
    overTime([
      { x: time, y: selected.light, color: '--faint' },
      { x: time, y: shown, color: '--accent' }
    ])
    fold()
  }
  /** Move the points of the selected star from where they are to its newest result. */
  const move = () => {
    const from = shown,
      to = results.get(selected),
      start = performance.now()
    cancelAnimationFrame(frame)
    const step = now => {
      const part = still.matches ? 1 : Math.min(1, Math.max(0, now - start) / 600),
        eased = 1 - (1 - part) ** 3
      shown = part < 1 ? from.map((v, i) => v + (to[i] - v) * eased) : to
      draw()
      if (part < 1) frame = requestAnimationFrame(step)
    }
    step(start)
  }
  const select = star => {
    names.children[selected.n].removeAttribute('aria-selected')
    names.children[star.n].setAttribute('aria-selected', 'true')
    selected = star
    title.textContent = star.name
    cancelAnimationFrame(frame)
    shown = results.get(star) ?? star.light
    draw()
    work()
  }
  const work = () => {
    while (waiting.has(selected) || (waiting.size && running < WORKERS - 1)) {
      const star = waiting.has(selected) ? selected : waiting.values().next().value,
        started = change
      waiting.delete(star)
      running++
      mark(star, 'running')
      setTimeout(() => {
        running--
        if (started === change) {
          const old = results.get(star)
          results.set(star, old?.k === k ? old : Object.assign(smooth(star.light, DAYS[k] * PER_DAY), { k }))
          mark(star, 'ready')
          if (star === selected && old?.k !== k) move()
        }
        work()
      }, star === selected ? 200 : 240 + 90 * ((star.n * 5) % 4))
    }
  }
  const run = () => {
    change++
    for (const star of stars) {
      waiting.add(star)
      mark(star, '')
    }
    work()
  }

  const setDays = knob(days, 24, by => {
    k = Math.min(DAYS.length - 1, Math.max(0, k + by))
    showDays()
    run()
  })
  const showDays = () => setDays(DAYS[k] < 1 ? DAYS[k] : DAYS[k].toFixed(1), k === 0, k === DAYS.length - 1)
  const setPeriod = value => {
    period = Math.min(5, Math.max(1.2, value))
    showPeriod(period.toFixed(2), period === 1.2, period === 5)
    fold()
  }
  const showPeriod = knob(turns, 4, by => {
    search?.()
    setPeriod(Math.round(100 * period + by) / 100)
    clearTimeout(later)
    later = setTimeout(run, 150)
  })

  names.onclick = e => {
    const star = stars[[...names.children].indexOf(e.target.closest('p'))]
    if (star) select(star)
  }
  names.onkeydown = e => {
    const star = stars[selected.n + ({ ArrowUp: -1, ArrowDown: 1 }[e.key] ?? NaN)]
    if (!star) return
    e.preventDefault()
    select(star)
  }

  // When the plots show, the script runs. Then the period goes from a wrong value to the right one, and the planet appears.
  const right = selected.period
  let search
  if (!still.matches) period = right - 0.34
  showDays()
  select(selected)
  setPeriod(period)
  seen(plots[0], run, '0px 0px -35% 0px')
  seen(
    plots[1],
    () => {
      if (still.matches || period === right) return
      let frame
      const from = period,
        start = performance.now() + 900
      const step = now => {
        const part = Math.min(1, Math.max(0, now - start) / 2600)
        setPeriod(from + (right - from) * (1 - (1 - part) ** 3))
        if (part < 1) frame = requestAnimationFrame(step)
      }
      frame = requestAnimationFrame(step)
      search = () => cancelAnimationFrame(frame)
    },
    '0px 0px -40% 0px'
  )
}

/* ---------- Lines typed in the REPL select stars in the app, and the plot shows them ---------- */
export function selected(el, stars, found) {
  const names = el.querySelector('.names')
  names.innerHTML = stars.map(s => `<p>${s.name}</p>`).join('')
  const plot = makePlot(el.querySelector('canvas'), { x: [0, 1], y: [0.98, 1.004], xlabel: 'Part of the orbit', ylabel: 'Brightness' })
  const series = found.map((s, k) => ({
    x: Float32Array.from({ length: N }, (_, i) => (((i / PER_DAY - s.start) / s.period + 0.5) % 1 + 1) % 1),
    y: flatten(s),
    color: `--series-${k + 1}`
  }))
  const select = () => {
    stars.forEach((s, k) => found.includes(s) && names.children[k].setAttribute('aria-selected', 'true'))
    plot(series)
  }
  if (still.matches) return select()
  plot([])
  const lines = [...el.querySelectorAll('.typed, .result')]
  /** Show or hide a line of the REPL, and the `julia>` before it. */
  const show = (line, visibility) => {
    line.style.visibility = visibility
    if (line.className === 'typed') line.previousElementSibling.style.visibility = visibility
  }
  for (const line of lines) show(line, 'hidden')
  seen(
    el,
    async () => {
      for (const line of lines) {
        await wait(350)
        show(line, '')
        if (line.className === 'result') continue
        const letters = line.textContent.length
        await line.animate({ clipPath: ['inset(0 100% 0 0)', 'inset(0)'] }, { duration: letters * 18, easing: `steps(${letters})` }).finished
      }
      await wait(250)
      select()
    },
    '0px 0px -35% 0px'
  )
}

/* ---------- Functions that call other packages, and what they return ---------- */
// Each result is two pictures on top of each other, without and with what the function computed. The second one appears from the
// left. The script that ran the functions in DataBrowser and drew the pictures is packages.jl.
export function packages(el) {
  const tabs = el.querySelector('.tabs'),
    title = el.querySelector('.name'),
    [codes, results] = [...el.querySelectorAll('.stack')].map(stack => [...stack.children])
  for (const result of results)
    result.innerHTML = ['before', 'after']
      .flatMap(part =>
        ['light', 'dark'].map(look => `<img class="${look} ${part}" src="figs/package-${result.dataset.name}-${part}-${look}.webp" width="1500" height="600" alt="">`)
      )
      .join('')
  const show = name => {
    for (const tab of tabs.children) tab.setAttribute('aria-pressed', tab.dataset.name === name)
    for (const part of [...codes, ...results]) part.classList.toggle('shown', part.dataset.name === name)
    const result = results.find(x => x.dataset.name === name)
    title.textContent = result.dataset.title
    if (!still.matches)
      for (const picture of result.querySelectorAll('.after'))
        picture.animate({ clipPath: ['inset(0 100% 0 0)', 'inset(0)'] }, { duration: 1400, delay: 250, easing: 'ease-in-out', fill: 'backwards' })
  }
  tabs.onclick = e => e.target.dataset.name && show(e.target.dataset.name)
  show('dsp')
  seen(el, () => show(tabs.querySelector('[aria-pressed="true"]').dataset.name), '0px 0px -45% 0px')
}

/* ---------- A view that is an HTML page: it runs in a frame, as in DataBrowserLive ---------- */
const TRANSIT = `<!doctype html>
<meta name="databrowser-view" content="Transit">
<meta name="databrowser-state" content="{}">
<style>
  body { margin: 0; background: #15161a }
  svg { display: block; width: 100vw; height: 100vh }
</style>

<svg viewBox="-3 -1.4 6 2.8">
  <circle id="star" r="1" fill="#ffa43d" />
  <circle id="planet" fill="#6aa5ff" />
</svg>

<script>
  const { read, subscribe } = databrowser
  let period = 1, stop

  // Follow the star that is selected in the list, and its metadata.
  subscribe('view/tree/selection', async () => {
    const [id] = (await read('view/tree/selection')).values
    const address = \`item/\${encodeURIComponent(id)}/metadata\`
    stop?.()
    stop = subscribe(address, async () => {
      for (const { name, value } of (await read(address)).fields ?? []) {
        if (name === 'radius') planet.setAttribute('r', value)
        if (name === 'period') period = value
      }
    })
  })

  // Move the planet: a day of its orbit takes one second.
  const still = matchMedia('(prefers-reduced-motion: reduce)').matches
  requestAnimationFrame(function move(time) {
    const angle = 2 * Math.PI * (still ? 0.1 : time / 1000 / period)
    planet.setAttribute('cx', 2.6 * Math.sin(angle))
    planet.setAttribute('cy', 0.4 * Math.cos(angle))
    planet.parentNode.append(Math.cos(angle) > 0 ? planet : star) // the last one is in front
    requestAnimationFrame(move)
  })
</script>
`
// The values that this page reads, for one star.
const chosen = ({ name, period, radius }) => {
  const id = `stars/${name}.csv`
  return {
    'view/tree/selection': { values: [id] },
    [`item/${encodeURIComponent(id)}/metadata`]: { fields: Object.entries({ period, radius }).map(([name, value]) => ({ name, value })) }
  }
}
/** Show the page `TRANSIT` in `el`, and return a function that selects a star for it. */
function transit(el, star) {
  let page
  seen(el, () => {
    page = frame(TRANSIT, 'The planet that passes in front of the selected star', chosen(star))
    el.append(page.view)
  })
  return next => {
    star = next
    page?.send(chosen(star))
  }
}

/* ---------- Views that are connected: what a visitor selects in one shows in the next ---------- */
//
//     Stars ──▶ All days ──▶ Selected days
//       │           └──────▶ Table
//       ├─────▶ Picture
//       └─────▶ Transit
export function connected(el, stars, selected) {
  const find = name => el.querySelector(name),
    names = find('.names'),
    [all, part] = [find('.days canvas'), find('.part canvas')],
    brush = find('.brush'),
    rows = find('tbody'),
    title = find('.days header b'),
    y = [0.978, 1.006]
  const time = Float32Array.from({ length: N }, (_, i) => i / PER_DAY)
  const allDays = makePlot(all, { x: [0, 27], y, ylabel: 'Brightness' }),
    someDays = makePlot(part, { x: [0, 27], y, xlabel: 'Time (days)', ylabel: 'Brightness', fill: '--star' }),
    zoom = widen(el, brush, someDays)
  let range = [9.2, 14.2]

  const place = () => {
    const [a, b] = range.map(allDays.at)
    brush.style.left = `${a}px`
    brush.style.width = `${b - a}px`
    zoom()
  }
  const show = next => {
    const length = next[1] - next[0],
      from = Math.min(27 - length, Math.max(0, next[0]))
    range = [from, from + length]
    place()
    brush.setAttribute('aria-valuenow', from.toFixed(1))
    brush.setAttribute('aria-valuetext', `day ${from.toFixed(1)} to ${range[1].toFixed(1)}`)
    someDays.zoom(range)
    const first = Math.ceil(range[0] * PER_DAY)
    rows.innerHTML = Array.from({ length: 15 }, (_, i) => first + i)
      .filter(i => i < N)
      .map(i => `<tr><td>${time[i].toFixed(3)}<td>${selected.light[i].toFixed(5)}<td>${flatten(selected)[i].toFixed(5)}`)
      .join('')
  }

  names.innerHTML = stars.map(s => `<p role="option">${s.name}</p>`).join('')
  const draw = transit(find('.transit'), selected)
  const select = star => {
    names.children[selected.n].removeAttribute('aria-selected')
    names.children[star.n].setAttribute('aria-selected', 'true')
    selected = star
    title.textContent = star.name
    find('.camera b').textContent = `${star.name}.png`
    camera(find('.camera canvas'), star)
    for (const plot of [allDays, someDays]) plot([{ x: time, y: star.light, color: '--accent' }])
    show(range)
    draw(star)
  }
  names.onclick = e => {
    const star = stars[[...names.children].indexOf(e.target.closest('p'))]
    if (star) select(star)
  }
  names.onkeydown = e => {
    const star = stars[selected.n + ({ ArrowUp: -1, ArrowDown: 1 }[e.key] ?? NaN)]
    if (!star) return
    e.preventDefault()
    select(star)
  }

  // The visitor moves the selected days, moves one end of them, or selects others.
  let touched = false
  const pad = brush.parentNode,
    dayAt = e => Math.min(27, Math.max(0, allDays.value((e.clientX - pad.getBoundingClientRect().left) / scaleOf(pad))))
  pad.onpointerdown = e => {
    e.preventDefault()
    touched = true
    pad.setPointerCapture(e.pointerId)
    const day = dayAt(e),
      old = range,
      near = 8 / (allDays.at(1) - allDays.at(0)),
      end = [0, 1].find(i => Math.abs(day - old[i]) < near)
    pad.onpointercancel = () => show(old) // the finger scrolls or zooms the page
    pad.onpointermove =
      end === undefined && day > old[0] && day < old[1]
        ? e => show(old.map(v => v + dayAt(e) - day))
        : e => {
            const fixed = end === undefined ? day : old[1 - end],
              moved = dayAt(e)
            if (Math.abs(moved - fixed) > 0.5) show([Math.min(fixed, moved), Math.max(fixed, moved)])
          }
  }
  pad.onlostpointercapture = () => (pad.onpointermove = null)
  brush.onkeydown = e => {
    const by = { ArrowLeft: -0.5, ArrowRight: 0.5 }[e.key]
    if (!by) return
    e.preventDefault()
    touched = true
    show(range.map(v => v + by))
  }

  select(selected)
  const sizes = new ResizeObserver(place)
  for (const x of [el, all]) sizes.observe(x)
  if (still.matches) return
  const [from, to] = [[1.5, 6.5], range]
  show(from)
  seen(
    all,
    () => {
      const start = performance.now() + 500
      const step = now => {
        if (touched) return
        const part = Math.min(1, Math.max(0, now - start) / 2200),
          eased = part < 0.5 ? 4 * part ** 3 : 1 - (2 - 2 * part) ** 3 / 2
        show(from.map((v, i) => v + (to[i] - v) * eased))
        if (part < 1) requestAnimationFrame(step)
      }
      requestAnimationFrame(step)
    },
    '0px 0px -40% 0px'
  )
}

/** The picture that the camera of a telescope takes of `star`: the star in the middle with its four rays, other stars around it,
    and noise in each pixel. A hot star is brighter and more blue than a cool one. */
function camera(canvas, star) {
  const w = 60,
    h = 38
  canvas.width = w
  canvas.height = h
  const c = canvas.getContext('2d'),
    image = c.createImageData(w, h)
  let seed = 7 + 7919 * star.n
  const random = () => (seed = (seed * 16807) % 2147483647) / 2147483647
  for (let k = 0; k < 5; k++) random() // the first numbers of seeds that are close together are close together too
  const others = Array.from({ length: 26 }, (_, k) => ({ x: random() * w, y: random() * h, light: k < 7 ? 0.3 + 0.5 * random() : 0.25 * random() })).filter(
    s => Math.hypot(s.x - w / 2, s.y - h / 2) > 8
  )
  const light = [2.2, 3.5, 6, 10][star.heat],
    tint = [
      [1, 0.72, 0.5],
      [1, 0.88, 0.7],
      [0.94, 0.96, 1],
      [0.74, 0.87, 1]
    ][star.heat]
  for (let i = 0; i < w * h; i++) {
    const x = (i % w) + 0.5,
      y = Math.floor(i / w) + 0.5,
      [dx, dy] = [Math.abs(x - w / 2 - 0.5), Math.abs(y - h / 2 - 0.5)]
    let v = 0.09 + 0.05 * random()
    for (const s of others) v += s.light * Math.exp(-((x - s.x) ** 2 + (y - s.y) ** 2) / 2.4)
    const glow = light * Math.exp(-(dx ** 2 + dy ** 2) / 4.5) + (Math.min(dx, dy) < 0.5 ? 0.16 * light * Math.exp(-Math.max(dx, dy) / 3.2) : 0)
    image.data.set([0, 1, 2].map(k => 255 * Math.min(1, v ** [1, 0.92, 0.8][k] + glow * tint[k])).concat(255), 4 * i)
  }
  c.putImageData(image, 0, 0)
}
/** The code of the page `TRANSIT`, for the window that shows it. */
export const transitCode = TRANSIT.trimEnd()

/* ---------- A window that floats over the views ---------- */
/** Open the window `el` above the path `link` while the mouse is on one of them. After a click on the path, or once the visitor
    moves the window by its title bar, it stays open until they close it. */
export function floating(el, link) {
  const app = el.parentNode,
    [bar] = el.children
  let kept = false,
    timer
  const place = (x, y) => {
    el.style.left = `${Math.max(0, Math.min(x, app.clientWidth - el.offsetWidth))}px`
    el.style.top = `${Math.max(0, Math.min(y, app.clientHeight - el.offsetHeight))}px`
  }
  const open = () => {
    clearTimeout(timer)
    if (!el.hidden) return
    el.hidden = false
    const scale = scaleOf(app),
      from = app.getBoundingClientRect(),
      at = link.getBoundingClientRect()
    place((at.left - from.left) / scale - 24, (at.top - from.top) / scale - 6 - el.offsetHeight)
  }
  const close = () => {
    clearTimeout(timer)
    kept = false
    el.hidden = true
  }
  link.onclick = () => {
    open()
    kept = true
  }
  for (const part of [link, el]) {
    part.onpointerenter = e => e.pointerType === 'mouse' && open()
    part.onpointerleave = e => {
      if (e.pointerType === 'mouse' && !kept) timer = setTimeout(close, 200) // the mouse needs a moment from the path to the window
    }
  }
  bar.lastElementChild.onclick = close
  addEventListener('keydown', e => e.key === 'Escape' && close())
  addEventListener('pointerdown', e => el.contains(e.target) || link.contains(e.target) || close())

  bar.onpointerdown = e => {
    if (e.target.closest('button')) return
    e.preventDefault()
    bar.setPointerCapture(e.pointerId)
    kept = true
    const scale = scaleOf(app),
      [x, y] = [el.offsetLeft - e.clientX / scale, el.offsetTop - e.clientY / scale]
    bar.onpointermove = e => place(x + e.clientX / scale, y + e.clientY / scale)
  }
  bar.onlostpointercapture = () => (bar.onpointermove = null)
}

/* ---------- Pictures made of squares, as large as the squares of the page ---------- */
const PIXELS = {
  scope: `
.##############.
.#............#.
.#...oo.......#.
.#..o..o.....o#.
.#.o....o...o.#.
.#o......o.o..#.
.#........o...#.
.##############.
...##......##...`,
  peaks: `
.....#..........
.....#..........
....###....o....
....###....o....
....###...ooo...
...#####..ooo...
...#####..ooo...
..#######ooooo..
################`,
  python: `
................
.####...#...#...
.#...#..#...#...
.#...#..#...#...
.####....####...
.#..........#...
.#.......###....
................
.oooooooooooo...`,
  agent: `
.##############.
.#............#.
.#.#..........#.
.#..#..ooooo..#.
.#.#..........#.
.#............#.
.#..####..##..#.
.#............#.
.##############.`
}
export function pixels(el) {
  const rows = PIXELS[el.dataset.pixels].trim().split('\n'),
    d = { '#': '', o: '' },
    left = Math.min(...rows.map(r => r.search(/[#o]/)).filter(x => x >= 0))
  rows.forEach((row, y) =>
    [...row].forEach((c, x) => {
      if (c in d) d[c] += `M${(x - left) * 8} ${y * 8}h7v7h-7z`
    })
  )
  el.innerHTML = `<svg viewBox="0 0 ${rows[0].length * 8 - 1} ${rows.length * 8 - 1}" aria-hidden="true" shape-rendering="crispEdges"><path d="${d['#']}"/><path class="hot" d="${d.o}"/></svg>`
}
