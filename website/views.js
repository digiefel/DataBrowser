// The views of the DataBrowser page: what each one shows and how it answers to the mouse. A view is an object, and to add one,
// write it here and put its name into a layout of planets.js. The views share the state `s` (the star, the period, the time)
// and draw with `pen`, which changes the plots that Julia recorded.
//
//     title, hint                  its title bar; the hint shows under the mouse
//     colors                       [plots, colour of the stylesheet, opacity], …
//     draw(u)       ──▶ changes    what stands still until the star, the period, the theme or the size changes
//     move(u, dt)   ──▶ changes    what moves in each frame
//     start(body)                  called once: the mouse, the finger and the keys
//
// `u` goes from 0 to 1 while a view opens. A view draws itself piece by piece in that time, `opening` seconds long.
import { TAU, DAYS, PER_DAY, N, FROM, TO, at, flatten, search, planetAt, slowly, brightness } from './project.js'
import { growing, color } from './figure.js'
import { follow } from './tiles.js'
import { makeStar } from './star.js'
import { makeWind } from './wind.js'

const PAPER = 24 // the distance between the lines of the graph paper, in pixels
// The colours of the stars, from cool to hot: the edge, the brightest parts and, on a light page, the spots.
const INK = {
  dark: [
    [
      [1, 0.4, 0.32],
      [1, 0.66, 0.5]
    ],
    [
      [1, 0.49, 0.28],
      [1, 0.84, 0.56]
    ],
    [
      [1, 0.66, 0.34],
      [1, 0.92, 0.66]
    ],
    [
      [0.42, 0.6, 1],
      [0.8, 0.9, 1]
    ]
  ],
  light: [
    [
      [0.84, 0.3, 0.24],
      [0.97, 0.55, 0.42],
      [0.6, 0.16, 0.12]
    ],
    [
      [0.92, 0.42, 0.22],
      [0.99, 0.68, 0.32],
      [0.72, 0.28, 0.12]
    ],
    [
      [0.93, 0.58, 0.16],
      [0.99, 0.8, 0.36],
      [0.72, 0.4, 0.08]
    ],
    [
      [0.28, 0.46, 0.9],
      [0.55, 0.74, 0.98],
      [0.14, 0.28, 0.66]
    ]
  ]
}
const NONE = new Float32Array([99, 99, 0, 99, 99, 0]) // a line out of sight, for a plot that has nothing to show
const within = (v, low = 0, high = 1) => Math.min(high, Math.max(low, v))
const part = (u, from, to) => within((u - from) / (to - from)) // the progress of one step of an opening
const soft = v => 1 - (1 - v) ** 3
const list = values => (values.length ? Float32Array.from(values) : NONE)
/** Lines across a view: at each x of `xs` and each y of `ys`. */
const lines = (xs, ys, [l, r, b, t]) =>
  Float32Array.from([...xs.flatMap(x => [x, b, 0, x, t, 0]), ...ys.flatMap(y => [l, y, 0, r, y, 0])])
/** Let the arrow keys change a view. */
const keys = (body, label, step, move) => {
  Object.assign(body, { tabIndex: 0, role: 'slider', ariaLabel: label })
  body.onkeydown = e => {
    const way = { ArrowLeft: -1, ArrowRight: 1 }[e.key]
    if (way) {
      e.preventDefault()
      move(way * step)
    }
  }
}

export function makeViews(s, pen) {
  const { points, square, mesh, camera } = pen

  /* ---------- The list of stars ---------- */
  const tree = {
    title: 'Stars',
    hint: 'Use the arrow keys',
    start(body) {
      body.innerHTML = '<table><thead><tr><th>Star<th>Period<th>Radius</thead><tbody></tbody></table>'
      const rows = s.stars.map((star, k) => {
        const row = body.querySelector('tbody').insertRow()
        row.style.setProperty('--row', k)
        row.innerHTML = `<td><button type="button" style="--heat:rgb(${INK.light[star.heat][1].map(v => 255 * v)})">${star.name}</button><td>${star.period.toFixed(2)} d<td>${star.radius.toFixed(3)}`
        row.onclick = () => s.choose(star)
        return row
      })
      this.chosen = () => rows.forEach((row, k) => row.setAttribute('aria-selected', s.stars[k] === s.star))
      this.chosen()
      arrows(body, rows)
    }
  }
  // The up and down keys scroll the page until the whole list is in view, then go through the stars, and after the last one
  // they scroll the page again.
  //
  //     page above the list ──▶ first star … last star ──▶ rest of the page     (down, and the same way back with up)
  const near = 80,
    spare = 10 // in pixels: more than one key press scrolls, and how much of the list may be out of view
  const arrows = (body, rows) =>
    addEventListener('keydown', e => {
      const step = { ArrowUp: -1, ArrowDown: 1 }[e.key],
        r = body.parentNode.getBoundingClientRect()
      if (!step || e.defaultPrevented || e.altKey || e.ctrlKey || e.metaKey || e.shiftKey || !r.height || r.top < 0) return
      const next = s.star.n + step,
        arrived = Math.max(0, Math.ceil(scrollY + r.bottom - innerHeight)),
        beyond = scrollY - arrived
      if (!rows[next] || beyond < (step > 0 ? -spare : -near)) return
      // On the way up, the page first goes back to where the list came into view. While a key is held, it may scroll past that.
      if (step < 0 && beyond > spare) {
        if (beyond < near) {
          e.preventDefault()
          scrollTo({ top: arrived, behavior: 'instant' })
        }
        return
      }
      if (beyond < -spare) scrollTo({ top: arrived, behavior: 'instant' })
      e.preventDefault()
      s.choose(s.stars[next])
      const row = rows[next].getBoundingClientRect(),
        b = body.getBoundingClientRect(),
        top = b.top + body.querySelector('thead').offsetHeight
      if (row.top < top) body.scrollTop -= top - row.top
      else if (row.bottom > b.bottom) body.scrollTop += row.bottom - b.bottom
      if (body.contains(document.activeElement)) rows[next].querySelector('button').focus({ preventScroll: true })
    })

  /* ---------- The star and its planet ---------- */
  const wind = makeWind()
  let drawing = null,
    unit = 100,
    before = null // the dots of the star, its wind, its radius in pixels, and where the planet and the mouse were
  let finer = 1,
    spent = 0 // on a slow computer, the grid of the star becomes coarser until a drawing takes less than 9 ms
  let mouse = null,
    held = null // the mouse, and the planet while it is dragged
  const circle = (x, y, r, sides = 48) => {
    const p = new Float32Array(3 * (sides + 1)),
      faces = new Uint32Array(3 * sides),
      edge = new Float32Array(6 * sides)
    p.set([x, y, 0])
    for (let k = 0; k < sides; k++) {
      p.set([x + r * Math.cos((TAU * k) / sides), y + r * Math.sin((TAU * k) / sides), 0], 3 * k + 3)
      faces.set([0, k + 1, ((k + 1) % sides) + 1], 3 * k)
    }
    for (let k = 0; k < sides; k++) {
      edge.set(p.subarray(3 * k + 3, 3 * k + 6), 6 * k)
      edge.set(p.subarray(3 * ((k + 1) % sides) + 3, 3 * ((k + 1) % sides) + 6), 6 * k + 3)
    }
    return { p, faces, edge }
  }
  // The star lights the side of the planet that faces it. In front of the star we see the night side, behind it the day side.
  // This is the part to fill with the colour of the text: the night on a light page, and the day on a dark one.
  const shade = ({ x, y, depth }, r, day) => {
    const flat = Math.hypot(x, y) || 1e-6,
      towards = -depth / Math.hypot(flat, depth),
      ux = -x / flat,
      uy = -y / flat,
      rows = 24,
      p = [],
      faces = []
    for (let k = 0; k <= rows; k++) {
      const w = Math.sin(Math.PI * (k / rows - 0.5)),
        half = Math.sqrt(Math.max(0, 1 - w * w)),
        line = -towards * half
      for (const u of day ? [line, half] : [-half, line]) p.push(x + r * (u * ux - w * uy), y + r * (u * uy + w * ux), 0)
      if (k < rows) faces.push(2 * k, 2 * k + 1, 2 * k + 3, 2 * k, 2 * k + 3, 2 * k + 2)
    }
    return [Float32Array.from(p), Uint32Array.from(faces)]
  }
  const place = (x, y) => {
    const [w, h] = pen.size('disc')
    return [((x - 0.5) * w) / unit, ((0.5 - y) * h) / unit]
  } // from the tile to radii of the star
  const disc = {
    title: 'Star with its planet',
    opening: 2.2,
    colors: [
      ['disc/paper', '--grid'],
      ['disc/planet disc/planet-back', '--ground'],
      ['disc/planet-edge disc/planet-shade disc/planet-back-edge disc/planet-back-shade disc/orbit', '--text'],
      ['disc/orbit-back', '--dim', 0.6],
      ['disc/squares', '--glow', 0.8]
    ],
    draw(u) {
      const { star } = s,
        [w, h] = pen.size('disc')
      unit = Math.min(0.4 * h, (0.47 * w) / (star.orbit + star.radius))
      const n = Math.round(finer * within((2.06 * unit) / 3, 48, 110))
      if (drawing?.n !== n) drawing = makeStar(n)
      const paper = [],
        a = w / 2 / unit,
        b = h / 2 / unit,
        step = PAPER / unit
      for (let k = 0; k * step < Math.max(a, b); k++)
        for (const v of k ? [-k * step, k * step] : [0]) {
          if (Math.abs(v) < a) paper.push(v, -b, 0, v, b, 0)
          if (Math.abs(v) < b) paper.push(-a, v, 0, a, v, 0)
        }
      // Below the dots, the star has a little of its colour.
      const ground = color('--ground'),
        ink = INK[s.dark ? 'dark' : 'light'][star.heat][0],
        round = circle(0, 0, within(1.8 * part(u, 0, 0.5) - 0.3), 160),
        disc = mesh('disc/ground', round.p, round.faces)
      disc.primitive.colors = {
        kind: 'uniform',
        rgba: [...ink.map((c, k) => ground[k] + (c - ground[k]) * (s.dark ? 0.08 : 0.12)), 1]
      }
      // The orbit, dashed behind the star. While the view opens, it is drawn from the planet onwards.
      const parts = 180,
        back = [],
        front = [],
        from = planetAt(star, s.now).angle,
        on = k => {
          const a = from + (TAU * k) / parts
          return [star.orbit * Math.sin(a), -star.height * Math.cos(a), 0]
        }
      for (let k = 0; k < parts * soft(part(u, 0.4, 0.75)); k++) {
        const line = Math.cos(from + (TAU * (k + 0.5)) / parts) > 0 ? front : back
        if (line === front || k % 2) line.push(...on(k), ...on(k + 1))
      }
      return [
        camera('disc', [-a, a, -b, b]),
        points('disc/paper', growing(Float32Array.from(paper), part(u, 0, 0.35))),
        disc,
        points('disc/orbit', list(front)),
        points('disc/orbit-back', list(back))
      ]
    },
    move(u, dt) {
      const { star } = s,
        spot = planetAt(star, s.now),
        { x, y, front } = spot,
        r = star.radius * soft(part(u, 0.6, 0.75)),
        changes = []
      // The planet and the mouse stir the surface, and the mouse moves the wind. A planet behind the star leaves it as it is.
      if (before) {
        if (front && before.star === star && Math.hypot(x - before.x, y - before.y) < 0.5)
          drawing.stir(x, y, (x - before.x) * 30, (y - before.y) * 30, r * 1.1 + 0.01)
        if (mouse && before.mouse && !held)
          drawing.stir(...mouse, (mouse[0] - before.mouse[0]) * 24, (mouse[1] - before.mouse[1]) * 24, 0.2)
      }
      wind.move(dt, s.clock, star.n, held ? null : mouse, before?.mouse)
      before = { x, y, star, mouse: mouse && [...mouse] }
      drawing.flow(dt)
      const start = performance.now(),
        dots = drawing.draw(s.clock, star.n, s.clock * 0.05, INK[s.dark ? 'dark' : 'light'][star.heat], 1 / unit, part(u, 0, 0.5))
      const [places, sizes, colors, squares] = wind.draw(
        s.clock,
        [x, y, 0.7 * r + 0.06],
        part(u, 0.3, 1),
        color('--dim'),
        1 / unit
      )
      if (u === 1) spent += (performance.now() - start - spent) * 0.08
      if (spent > 9 && finer > 0.6) {
        finer *= 0.85
        spent = 0
        s.changed()
      }
      changes.push(
        mesh('disc/fill', dots.positions, dots.faces, dots.colors),
        pen.dots('disc/wind', places, sizes, colors),
        points('disc/squares', squares)
      )
      const away = { x: 99, y: 99, depth: 1 }
      for (const [id, shown] of [
        ['disc/planet', front],
        ['disc/planet-back', !front]
      ]) {
        const now = shown && r ? spot : away,
          c = circle(now.x, now.y, r || 0.1)
        changes.push(mesh(id, c.p, c.faces), mesh(id + '-shade', ...shade(now, r || 0.1, s.dark)), points(id + '-edge', c.edge))
      }
      return changes
    },
    start(body) {
      const reach = matchMedia('(pointer: coarse)').matches ? 34 : 10 // how far from the planet it can still be taken, in pixels
      const planet = () => planetAt(s.star, s.to ?? s.now)
      const grabs = (x, y) => {
        const [a, b] = place(x, y),
          p = planet(),
          hidden = !p.front && Math.hypot(p.x, p.y) < 1
        return !hidden && Math.hypot(p.x - a, p.y - b) * unit < s.star.radius * unit + reach
      }
      follow(body, {
        grabs,
        down: (x, y, e, holds) => {
          const [a, b] = place(x, y),
            p = planet()
          if (holds) {
            held = { dx: p.x - a, dy: p.y - b, way: Math.sign(s.speed) || 1 }
            s.hold('disc', s.now)
          }
        },
        // The planet goes to the point of its orbit that is nearest to the mouse, not far from where it was. At the ends of the
        // orbit two ways are as near, and it goes on as it went before.
        at: (x, y) => {
          mouse = place(x, y)
          body.style.cursor = held ? 'grabbing' : grabs(x, y) ? 'grab' : ''
          if (held) {
            const { star } = s,
              to = s.to ?? s.now,
              tx = mouse[0] + held.dx,
              ty = mouse[1] + held.dy
            let best = Infinity,
              step = 0
            for (let k = -60; k <= 60; k++) {
              const p = planetAt(star, to + ((k / 60) * star.period) / 7),
                far = Math.hypot(p.x - tx, (p.y - ty) * 0.6) - (0.02 * held.way * k) / 60 + (0.012 * Math.abs(k)) / 60
              if (far < best) {
                best = far
                step = k
              }
            }
            if (Math.abs(step) > 1) held.way = Math.sign(step)
            s.hold('disc', to + ((step / 60) * star.period) / 7)
          }
          s.wake()
        },
        up: e => {
          if (held) {
            held = null
            s.release(true)
            body.style.cursor = ''
            if (e.pointerType !== 'mouse') mouse = null
          }
        },
        left: () => {
          if (!held) mouse = null
        }
      })
    }
  }

  /* ---------- The brightness over time ---------- */
  const limits = { time: [0, 6, 0.976, 1.0068], orbit: [0, 1, 0, 1], find: [0, 1, 0, 1.15], all: [1, 3.5, 0.04, 0.145] }
  const days = Array.from({ length: DAYS + 1 }, (_, d) => d)
  let middle = 3 // the day in the middle of the view
  const span = () => within(pen.size('time')[0] / 75, 3, 6) // how many days fit
  const time = {
    title: 'Brightness over time',
    hint: 'Move along it to move the planet',
    opening: 1.2,
    colors: [
      ['time/grid time/paper', '--grid'],
      ['time/ticks', '--dim'],
      ['time/points', '--accent'],
      ['time/now time/handle', '--star']
    ],
    draw(u) {
      const { light } = s.star,
        shown = span(),
        first = middle - shown / 2,
        count = u < 1 ? within(Math.ceil((first + shown * u) * PER_DAY), 1, u ? N : 1) : N,
        values = new Float32Array(3 * count)
      for (let i = 0; i < count; i++) {
        values[3 * i] = i / PER_DAY
        values[3 * i + 1] = light[i]
      }
      const from = Math.floor(first),
        seen = u < 1 ? days.slice(Math.max(0, from), from + shown + 2) : days
      return [
        points('time/grid', growing(lines(seen, [0.98, 0.99, 1], [-1, DAYS + 1, 0, 2]), part(u, 0, 0.6))),
        points('time/points', values)
      ]
    },
    move(u, dt) {
      const { now, star } = s,
        shown = span()
      if (s.holder !== 'time') {
        const m = within(now, shown / 2, DAYS - shown / 2)
        middle = Math.abs(m - middle) > 8 || s.still ? m : middle + (m - middle) * (1 - Math.exp(-6 * dt))
      }
      limits.time[0] = middle - shown / 2
      limits.time[1] = middle + shown / 2
      return [
        camera('time', limits.time),
        points('time/now', u > 0.7 ? new Float32Array([now, 0, 0, now, 2, 0]) : NONE),
        square('time/handle', ...(u > 0.7 ? [now, brightness(star, now)] : [99, 99]))
      ]
    },
    start(body) {
      follow(body, { at: x => s.hold('time', middle + (x - 0.5) * span()), left: () => s.release() })
      keys(body, 'Time in days', 0.05, step => s.go(step))
    }
  }

  /* ---------- Each orbit as a line, with the first one at the top ---------- */
  // With the period of the planet, the dips are above each other. `line(t)` is where the time `t` is: along the line, its height, and its number.
  const orbits = () => DAYS / s.period + 2.7,
    line = t => {
      const v = (t - s.star.start) / s.period + 0.5,
        k = Math.floor(v)
      return [v - k, 1 - (k + 1.7) / orbits(), k]
    }
  const scale = () => 1.7 / orbits() / (1.2 * s.star.radius ** 2) // from brightness to height
  const orbit = {
    title: 'Brightness orbit by orbit',
    opening: 1.4,
    colors: [
      ['orbit/grid', '--grid'],
      ['orbit/ticks', '--dim'],
      ['orbit/lines', '--accent', 0.42],
      ['orbit/row', '--accent'],
      ['orbit/dips orbit/handle', '--star']
    ],
    draw(u) {
      const values = flatten(s.star),
        high = scale(),
        all = [],
        dips = [],
        limit = -0.4 * 1.2 * s.star.radius ** 2
      let [x, base, k] = line(0),
        y = base
      for (let i = 1; i < N * part(u, 0.1, 1); i++) {
        const [x1, base1, k1] = line(i / PER_DAY),
          drop = values[i] - 1,
          y1 = base1 + high * drop
        if (k1 === k) (drop < limit ? dips : all).push(x, y, 0, x1, y1, 0)
        x = x1
        y = y1
        k = k1
      }
      return [
        camera('orbit', limits.orbit),
        points('orbit/grid', growing(lines([0.25, 0.5, 0.75], [], limits.orbit), part(u, 0, 0.4))),
        points('orbit/lines', list(all)),
        points('orbit/dips', list(dips))
      ]
    },
    move(u) {
      if (u < 1) return [points('orbit/row', NONE), square('orbit/handle', 99, 99)]
      const { star, now, period } = s,
        [x, base, k] = line(now),
        row = [],
        values = flatten(star),
        high = scale()
      const first = Math.max(1, Math.ceil(((k - 0.5) * period + star.start) * PER_DAY) + 1),
        last = Math.min(N - 1, Math.floor(now * PER_DAY))
      for (let i = first; i <= last; i++) {
        const [a, b] = line((i - 1) / PER_DAY),
          [c, d] = line(i / PER_DAY)
        if (a < c) row.push(a, b + high * (values[i - 1] - 1), 0, c, d + high * (values[i] - 1), 0)
      }
      return [
        points('orbit/row', list(row)),
        square('orbit/handle', x, base + high * (brightness(star, now) - slowly(star, now)))
      ]
    },
    start(body) {
      follow(body, {
        left: () => s.release(),
        at: (x, y) =>
          s.hold(
            'orbit',
            s.star.start + s.period * (within(Math.round(y * orbits() - 1.95), -1, Math.floor(DAYS / s.period)) + x - 0.5)
          )
      })
    }
  }

  /* ---------- The period ---------- */
  const find = {
    title: 'Period',
    opening: 1,
    colors: [
      ['find/ticks', '--dim'],
      ['find/curve', '--accent'],
      ['find/line find/handle', '--star']
    ],
    draw(u) {
      const curve = search(s.star),
        x = at(s.period)
      pen.title('find', `Period: ${s.period.toFixed(2)} days`)
      return [
        camera('find', limits.find),
        points('find/curve', curve.subarray(0, 3 * Math.max(2, Math.round((curve.length / 3) * u)))),
        points('find/line', u > 0.6 ? new Float32Array([x, 0, 0, x, 2, 0]) : NONE),
        square('find/handle', u > 0.6 ? x : 99, 0.575)
      ]
    },
    start(body) {
      const fold = u => {
        u = within(u)
        let period = FROM * (TO / FROM) ** u
        // Near the period of the planet, take exactly that one: a pixel is wider than the peak.
        if (Math.abs(at(s.star.period) - u) * body.clientWidth < 5) period = s.star.period
        s.fold(period)
      }
      let dragged = false
      follow(body, {
        down: () => {
          dragged = true
        },
        at: x => {
          if (dragged) fold(x)
        },
        up: () => {
          dragged = false
        },
        left: () => {}
      })
      keys(body, 'Period in days', 0.004, step => fold(at(s.period) + step))
    }
  }

  /* ---------- All planets, by period and radius ---------- */
  const all = {
    title: 'Planet radius by period',
    opening: 1.2,
    colors: [
      ['all/grid', '--grid'],
      ['all/ticks', '--dim'],
      ['all/points', '--accent', 0.38],
      ['all/cross', '--star', 0.55],
      ['all/chosen', '--star']
    ],
    draw(u) {
      const { star, stars } = s,
        [l, , b] = limits.all,
        { period: x, radius: y } = star,
        last = part(u, 0.75, 1)
      return [
        camera('all', limits.all),
        points('all/grid', growing(lines([1.5, 2, 2.5, 3], [0.06, 0.08, 0.1, 0.12, 0.14], limits.all), part(u, 0, 0.5))),
        points(
          'all/points',
          Float32Array.from(
            stars.flatMap((p, k) => (k < stars.length * part(u, 0.3, 0.8) ? [p.period, p.radius, 0] : [99, 99, 0]))
          )
        ),
        points(
          'all/cross',
          last
            ? new Float32Array([
                x,
                b + (y - b) * (1 - last),
                0,
                x,
                y + (1 - y) * last,
                0,
                l + (x - l) * (1 - last),
                y,
                0,
                x + (20 - x) * last,
                y,
                0
              ])
            : NONE
        ),
        square('all/chosen', last ? x : 99, y)
      ]
    },
    start(body) {
      body.onclick = e => {
        const box = body.getBoundingClientRect(),
          [l, r, b, t] = limits.all
        const far = p =>
          Math.hypot(
            box.left + (box.width * (p.period - l)) / (r - l) - e.clientX,
            box.bottom - (box.height * (p.radius - b)) / (t - b) - e.clientY
          )
        s.choose(s.stars.reduce((a, p) => (far(p) < far(a) ? p : a)))
      }
    }
  }
  return { tree, disc, time, orbit, find, all }
}
