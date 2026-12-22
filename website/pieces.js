// The working pieces of the page. Each function gets the element that it fills, and knows nothing of the rest of the page.
// The text around a piece is in index.html.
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

const still = matchMedia('(prefers-reduced-motion: reduce)')
const wait = ms => new Promise(done => setTimeout(done, ms))

/* ---------- The script with a value that the visitor changes, and the stars that DataBrowser runs it on ---------- */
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
const WORKERS = 4,
  DAYS = [0.25, 0.5, 1, 2, 4, 8]
export function script(el, stars, selected) {
  const [less, more] = el.querySelectorAll('.step button'),
    value = el.querySelector('output'),
    names = el.querySelector('.names'),
    title = el.querySelector('.name')
  const plot = makePlot(el.querySelector('canvas'), { x: [0, 27], y: [0.978, 1.006], xlabel: 'Time (days)', ylabel: 'Brightness' })
  const time = Float32Array.from({ length: N }, (_, i) => i / PER_DAY)
  const results = new Map(), // the newest result of each star
    waiting = new Set()
  let k = DAYS.indexOf(1),
    change = 0, // counts the changes of the script, so that a result of an older script is thrown away
    running = 0,
    shown,
    frame

  names.innerHTML = stars.map(s => `<p role="option">${s.name}<i></i></p>`).join('')
  const mark = (star, state) => (names.children[star.n].lastChild.className = state)
  const draw = () =>
    plot([
      { x: time, y: selected.light, color: '--faint' },
      { x: time, y: shown, color: '--accent' }
    ])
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
          results.set(star, smooth(star.light, DAYS[k] * PER_DAY))
          mark(star, 'ready')
          if (star === selected) move()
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
  const step = by => {
    k += by
    value.textContent = DAYS[k] < 1 ? DAYS[k] : DAYS[k].toFixed(1)
    less.disabled = k === 0
    more.disabled = k === DAYS.length - 1
    run()
  }
  less.onclick = () => step(-1)
  more.onclick = () => step(1)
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
  select(selected)
  seen(el.querySelector('canvas'), run, '0px 0px -35% 0px')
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
  requestAnimationFrame(function move(time) {
    const angle = 2 * Math.PI * time / 1000 / period
    planet.setAttribute('cx', 2.6 * Math.sin(angle))
    planet.setAttribute('cy', 0.4 * Math.cos(angle))
    planet.parentNode.append(Math.cos(angle) > 0 ? planet : star)   // the last one is in front
    requestAnimationFrame(move)
  })
</script>
`
// What DataBrowserLive gives to such a page, for one star.
const bridge = (id, metadata, frozen) => `<script>{
  self.databrowser = { view: { id: 'transit', state: {} },
    read: async address => address === 'view/tree/selection' ? { kind: 'array', values: [${JSON.stringify(id)}] } : { kind: 'structure', fields: ${JSON.stringify(Object.entries(metadata).map(([name, value]) => ({ name, value })))} },
    subscribe(address, f) { queueMicrotask(f); return () => {} },
    write() {}, request: async () => {} }
  ${frozen ? 'const once = requestAnimationFrame.bind(self); let n = 0; self.requestAnimationFrame = f => n++ < 2 ? once(() => f(380)) : 0' : ''}
}<\/script>`
export function transit(el, { name, period, radius }) {
  seen(el, () => {
    const frame = document.createElement('iframe')
    frame.sandbox.add('allow-scripts')
    frame.title = `The orbit of the planet of ${name}`
    frame.srcdoc = bridge(`stars/${name}.csv`, { period, radius }, still.matches) + TRANSIT
    el.append(frame)
  })
}
