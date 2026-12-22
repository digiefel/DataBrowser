// The working pieces of the page. Each function gets the element that it fills, and knows nothing of the rest of the page.
// The text around a piece is in index.html.
import { makePlot } from './plots.js'
import { PER_DAY, N, flatten, smooth } from './project.js'

/** Call `f` once, when `el` comes near the window for the first time. */
export const seen = (el, f) =>
  new IntersectionObserver(
    (all, o) => {
      if (all.some(e => e.isIntersecting)) {
        o.disconnect()
        f()
      }
    },
    { rootMargin: '300px' }
  ).observe(el)

/* ---------- The script with a value that the visitor changes ---------- */
const DAYS = [0.25, 0.5, 1, 2, 4, 8]
export function script(el, star) {
  const [less, more] = el.querySelectorAll('.step button'),
    value = el.querySelector('output')
  const plot = makePlot(el.querySelector('canvas'), { x: [0, 27], y: [0.978, 1.006], xlabel: 'Time (days)', ylabel: 'Brightness' })
  const time = Float32Array.from({ length: N }, (_, i) => i / PER_DAY)
  let k = DAYS.indexOf(1)
  const draw = () => {
    value.textContent = DAYS[k] < 1 ? DAYS[k] : DAYS[k].toFixed(1)
    less.disabled = k === 0
    more.disabled = k === DAYS.length - 1
    plot([
      { x: time, y: star.light, color: '--faint' },
      { x: time, y: smooth(star.light, DAYS[k] * PER_DAY), color: '--accent' }
    ])
  }
  less.onclick = () => (k--, draw())
  more.onclick = () => (k++, draw())
  draw()
}

/* ---------- The stars that a query found, selected in the list and drawn together ---------- */
export function selected(el, stars, found) {
  el.querySelector('.names').innerHTML = stars.map(s => `<p${found.includes(s) ? ' aria-selected="true"' : ''}>${s.name}</p>`).join('')
  const plot = makePlot(el.querySelector('canvas'), { x: [0, 1], y: [0.98, 1.004], xlabel: 'Part of the orbit', ylabel: 'Brightness' })
  plot(
    found.map((s, k) => ({
      x: Float32Array.from({ length: N }, (_, i) => (((i / PER_DAY - s.start) / s.period + 0.5) % 1 + 1) % 1),
      y: flatten(s),
      color: `--series-${k + 1}`
    }))
  )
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
const bridge = (id, metadata, still) => `<script>{
  self.databrowser = { view: { id: 'transit', state: {} },
    read: async address => address === 'view/tree/selection' ? { kind: 'array', values: [${JSON.stringify(id)}] } : { kind: 'structure', fields: ${JSON.stringify(Object.entries(metadata).map(([name, value]) => ({ name, value })))} },
    subscribe(address, f) { queueMicrotask(f); return () => {} },
    write() {}, request: async () => {} }
  ${still ? 'const once = requestAnimationFrame.bind(self); let n = 0; self.requestAnimationFrame = f => n++ < 2 ? once(() => f(380)) : 0' : ''}
}<\/script>`
export function transit(el, { name, period, radius }) {
  seen(el, () => {
    const frame = document.createElement('iframe')
    frame.sandbox.add('allow-scripts')
    frame.title = `The orbit of the planet of ${name}`
    frame.srcdoc = bridge(`stars/${name}.csv`, { period, radius }, matchMedia('(prefers-reduced-motion: reduce)').matches) + TRANSIT
    el.append(frame)
  })
}
