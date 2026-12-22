// The working pieces of the pages. Each function gets the element that it fills, and knows nothing of the rest of the page.
// The text around a piece is in index.html.
const node = (html, at) => {
  at.insertAdjacentHTML('beforeend', html)
  return at.lastElementChild
}
/** Call `f` once, when `el` is in the window for the first time. */
export const seen = (el, f) =>
  new IntersectionObserver(
    (all, o) => {
      if (all.some(e => e.isIntersecting)) {
        o.disconnect()
        f()
      }
    },
    { threshold: 0.35 }
  ).observe(el)

/* ---------- Buttons that show one of several elements: data-show is the id of the element ---------- */
export function choices(root) {
  for (const b of root.querySelectorAll('[data-show]'))
    b.addEventListener('click', () => {
      for (const other of b.parentNode.querySelectorAll('[data-show]')) {
        other.setAttribute('aria-pressed', other === b)
        document.getElementById(other.dataset.show).hidden = other !== b
      }
    })
}

/* ---------- The calls of a project's functions: which ones run again after a change ----------
   Each cell of the grid is one call, `calls[f][s]` for the function f and the star s:

                 01  02  03  …                      ''      no result yet
       read      ■   ■   ◪                          'run'   the call runs
       process   ■   ◪   □       four at a time     'done'  its result is there
       analyze   □   □   □                          'kept'  its result came back from the disk          */
const FUNCTIONS = [
    ['read', 210],
    ['process', 380],
    ['analyze', 170]
  ],
  WORKERS = 4
export function runs(el, stars = 12) {
  el.innerHTML = `<div class="calls" style="--n:${stars}"></div><div class="buttons"></div><p class="state" aria-live="polite"></p>`
  const [grid, buttons, state] = el.children,
    calls = FUNCTIONS.map(() => [])
  const columns = Array.from({ length: stars }, (_, s) => String(s + 1).padStart(2, '0'))
  grid.innerHTML =
    '<span></span>' + columns.map((n, s) => `<button type="button" data-s="${s}" aria-label="Star ${n}">${n}</button>`).join('')
  FUNCTIONS.forEach(([name], f) => {
    node(`<b>${name}</b>`, grid)
    for (let s = 0; s < stars; s++) calls[f][s] = node(`<i data-s="${s}"></i>`, grid)
  })
  let queue = [],
    running = 0,
    count = 0,
    first = 6,
    end = '',
    round = 0
  const say = text => {
    state.textContent = text
  }
  const choose = s => {
    first = s
    for (const x of grid.querySelectorAll('[data-s]')) x.toggleAttribute('data-first', +x.dataset.s === s)
    buttons.children[1].textContent = `Save Star ${columns[s]}.csv`
  }
  // A call can start when no call above it waits or runs. Among those, first the star that you look at, then all files are read before the rest.
  const next = () => {
    const ready = queue.filter(
      ([f, s]) => !queue.some(([g, r]) => r === s && g < f) && !(f && calls[f - 1][s].className === 'run')
    )
    ready.sort(([f, s], [g, r]) => (r === first) - (s === first) || f - g || s - r)
    return ready[0]
  }
  const work = () => {
    const mine = round
    while (running < WORKERS) {
      const job = next()
      if (!job) break
      const [f, s] = job
      queue.splice(queue.indexOf(job), 1)
      running++
      count++
      calls[f][s].className = 'run'
      say(`${FUNCTIONS[f][0]} · Star ${columns[s]}`)
      setTimeout(
        () => {
          if (mine !== round) return
          calls[f][s].className = 'done'
          running--
          work()
        },
        FUNCTIONS[f][1] * (0.8 + 0.4 * Math.random())
      )
    }
    if (!running && !queue.length) say(`${count === 0 ? 'No calls' : count + ' calls'}. ${end}`)
  }
  // `lost` are the cells whose result is out of date. A cell that is in `cells` alone keeps its result and runs again.
  const go = (cells, text, lost = cells) => {
    round++
    running = 0
    count = 0
    end = text
    queue = cells
    for (const row of calls) for (const c of row) if (c.className === 'run') c.className = 'done' // the last round was not over
    for (const [f, s] of lost) calls[f][s].className = ''
    work()
  }
  const all = () => calls.flatMap((row, f) => row.map((_, s) => [f, s]))
  const actions = [
    ['Open the project', () => go(all(), 'Every file is read, processed and analyzed.')],
    [
      '',
      () => {
        // calls that have not run yet still have to
        const has = (f, s) => ['done', 'kept'].includes(calls[f][s].className),
          left = all().filter(([f, s]) => s !== first && !(has(f, s) && (f || has(1, s))))
        const own = [
          [0, first],
          [1, first],
          [2, first]
        ]
        go([...own, ...left], left.length ? 'The other stars were not finished yet.' : 'The other stars keep their results.', [
          ...own,
          ...left.filter(([f, s]) => !has(f, s))
        ])
      }
    ],
    [
      'Close it, and open it again',
      () => {
        go([], 'The results came back from the disk.')
        for (const row of calls)
          row.forEach((c, s) => {
            c.className = ''
            c.style.setProperty('--wait', s * 25 + 'ms')
            void c.offsetWidth
            c.className = 'kept'
          })
      }
    ],
    [
      'Change process',
      () =>
        go(
          all(),
          'What read found stays, but process needs the data of each file, so read runs again too.',
          all().filter(([f]) => f)
        )
    ]
  ]
  for (const [text, act] of actions) node(`<button type="button" class="button quiet">${text}</button>`, buttons).onclick = act
  grid.onclick = e => {
    const s = e.target.dataset.s
    if (s !== undefined) choose(+s)
  }
  choose(6)
  say('No calls yet.')
  seen(el, actions[0][1])
}

/* ---------- A view that the reader changes: its page runs in a frame, as in DataBrowserLive ---------- */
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
// What DataBrowserLive gives to such a page, for the 12 stars of this one. The page that holds the frame sends the id of the selected star.
const bridge = (metadata, still) => `<script>{
  const metadata = ${JSON.stringify(metadata)}, following = new Map(), tree = 'view/tree/selection'
  let selected = Object.keys(metadata)[3]
  addEventListener('message', e => { if (e.data in metadata) { selected = e.data; for (const f of following.get(tree) ?? []) f() } })
  addEventListener('error', e => parent.postMessage({ transit: e.message }, '*')); addEventListener('unhandledrejection', e => parent.postMessage({ transit: String(e.reason) }, '*'))
  self.databrowser = { view: { id: 'transit', state: {} },
    read: async address => address === tree ? { kind: 'array', values: [selected] } : { kind: 'structure', fields: Object.entries(metadata[decodeURIComponent(address.split('/')[1])]).map(([name, value]) => ({ name, value })) },
    subscribe(address, f) { if (!following.has(address)) following.set(address, new Set()); following.get(address).add(f); queueMicrotask(f); return () => following.get(address).delete(f) },
    write() {}, request: async () => {} }
  ${still ? 'const once = requestAnimationFrame.bind(self); let n = 0; self.requestAnimationFrame = f => n++ < 2 ? once(() => f(380)) : 0' : ''}
  parent.postMessage({ transit: '' }, '*')
}<\/script>`
export function mod(el, area, state, planets) {
  const [names, place] = el.children,
    under = area.previousElementSibling
  const id = s => `stars/${s.name}.csv`,
    metadata = Object.fromEntries(planets.map(s => [id(s), { period: s.period, radius: s.radius }]))
  let frame,
    chosen = planets[3],
    timer
  const colored = text =>
    text
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/(\/\/ .*)$/gm, '<em>$1</em>')
      .replace(/\b(const|let|function|async|await|for|of|if)\b(?= )/g, '<b>$1</b>')
      .replace(/(&lt;\/?(?:meta|style|svg|circle|script|!doctype))/g, '<b>$1</b>')
  const draw = () => {
    const old = frame
    frame = document.createElement('iframe')
    frame.sandbox.add('allow-scripts')
    frame.title = 'The view that the code draws'
    frame.onload = () => old?.remove() // until then the old drawing shows through
    frame.srcdoc = bridge(metadata, matchMedia('(prefers-reduced-motion: reduce)').matches) + area.value
    place.append(frame)
  }
  const color = () => {
    under.innerHTML = colored(area.value) + '\n'
  }
  area.value = TRANSIT
  color()
  area.oninput = () => {
    color()
    clearTimeout(timer)
    timer = setTimeout(draw, 300)
  }
  area.onscroll = () => {
    under.scrollTop = area.scrollTop
    under.scrollLeft = area.scrollLeft
  }
  for (const s of planets)
    node(`<button type="button" aria-pressed="${s === chosen}">${s.name}</button>`, names).onclick = e => {
      chosen = s
      for (const b of names.children) b.setAttribute('aria-pressed', b === e.target)
      frame?.contentWindow?.postMessage(id(s), '*')
    }
  let answered = false
  addEventListener('message', e => {
    if (e.source !== frame?.contentWindow || e.data?.transit === undefined) return
    if (!answered) answered = true
    state.textContent = e.data.transit
    if (!e.data.transit) frame.contentWindow.postMessage(id(chosen), '*')
  })
  seen(el, () => {
    draw()
    setTimeout(() => {
      if (!answered) frame.remove()
    }, 4000)
  }) // where frames are not allowed, the picture behind them stays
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

/* ---------- The list of places to go to, as the command palette of the application: Alt+P ---------- */
export function palette(button, here) {
  const box = node(
    '<dialog class="palette" aria-label="Go to"><input type="text" placeholder="Go to" aria-label="Go to" autocomplete="off"><ul></ul></dialog>',
    document.body
  )
  const [input, list] = box.children
  const heads = () =>
    [...document.querySelectorAll('h1, h2')].map(h => ({
      text: h.textContent,
      note: '',
      go: () =>
        h
          .closest('.hero, .group')
          .scrollIntoView({ behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' })
    }))
  const all = () => [
    ...heads(),
    ...[...document.querySelectorAll('footer a')].map(a => ({ text: a.textContent, note: 'link', go: () => a.click() })),
    { text: 'Change between light and dark', note: 'theme', go: () => document.getElementById('theme').click() }
  ]
  let found = [],
    at = 0
  const show = () => {
    const words = input.value.toLowerCase().split(/\s+/)
    found = all().filter(x => words.every(w => x.text.toLowerCase().includes(w)))
    at = Math.min(at, Math.max(found.length - 1, 0))
    list.replaceChildren(
      ...found.map((x, k) => {
        const li = document.createElement('li'),
          small = document.createElement('small')
        li.textContent = x.text
        small.textContent = x.note
        li.append(small)
        li.ariaSelected = k === at
        li.onclick = () => choose(k)
        return li
      })
    )
    list.children[at]?.scrollIntoView({ block: 'nearest' })
  }
  const choose = k => {
    box.close()
    found[k]?.go()
  }
  const open = () => {
    input.value = ''
    at = 0
    box.showModal()
    show()
  }
  input.oninput = () => {
    at = 0
    show()
  }
  box.onkeydown = e => {
    const step = { ArrowUp: -1, ArrowDown: 1 }[e.key]
    if (step) {
      e.preventDefault()
      at = (at + step + found.length) % found.length
      show()
    } else if (e.key === 'Enter') {
      e.preventDefault()
      choose(at)
    }
  }
  box.onclick = e => {
    if (e.target === box) box.close()
  }
  button.onclick = open
  addEventListener('keydown', e => {
    if (e.altKey && e.code === 'KeyP') {
      e.preventDefault()
      box.open ? box.close() : open()
    }
  })
  // The bar shows the heading of the part that is in the window.
  const parts = [...document.querySelectorAll('.group')].filter(g => g.querySelector('h2'))
  const place = () => {
    const y = innerHeight * 0.45
    here.textContent = (parts.findLast(g => g.getBoundingClientRect().top < y) ?? parts[0]).querySelector('h2').textContent
  }
  addEventListener('scroll', place, { passive: true })
  place()
}
