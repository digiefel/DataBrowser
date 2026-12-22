// The header of the DataBrowser page: a project with 12 stars in tiled views, as in DataBrowserLive. WgpuMakie draws the plots
// in one canvas under the tiles.
//
//     project.js   the stars and the calculations ─┐
//     views.js     what each view shows           ─┼─▶ planets.js: the layouts, the time, one frame after the other
//     tiles.js     lines and squares              ─┤
//     figure.js    WgpuMakie's viewer             ─┘
//
//     mouse on a view ──▶ `s.now`, a day from 0 to 27 ──▶ the planet in front of its star
//                                                     ├─▶ the square on the brightness over time
//                                                     └─▶ the square on the line of this orbit
import { openFigure, load, flat, color, floats } from './figure.js'
import { makeTiles } from './tiles.js'
import { makeText } from './opening.js'
import { makeViews } from './views.js'
import { DAYS, N, makeStars } from './project.js'

// Where the views stand, for each size of window; tiles.js explains the notation. The first layout that fits is used.
// `pictures` is the layout whose pictures show without WebGPU, if it isn't the layout itself.
const LAYOUTS = [
  {
    name: 'phone',
    when: '(max-width: 559px)',
    tree: ['y', 0.44, ['x', 0.31, 'tree', 'disc'], ['y', 0.33, 'time', ['x', 0.5, 'orbit', ['y', 0.5, 'find', 'all']]]]
  },
  {
    name: 'short',
    when: '(max-height: 479px)',
    pictures: 'phone',
    tree: ['x', 0.17, 'tree', ['x', 0.5, ['y', 0.66, 'disc', 'time'], ['x', 0.5, 'orbit', ['y', 0.5, 'find', 'all']]]]
  },
  {
    name: 'medium',
    when: '(max-width: 899px)',
    tree: ['y', 0.58, ['x', 0.36, 'tree', 'disc'], ['x', 0.5, ['y', 0.56, 'time', 'find'], ['y', 0.5, 'orbit', 'all']]]
  },
  {
    name: 'wide',
    tree: [
      'x',
      0.31,
      ['y', 0.5, 'intro', 'tree'],
      ['x', 0.635, ['y', 0.64, 'disc', 'time'], ['y', 0.5, 'orbit', ['y', 0.33, 'find', 'all']]]
    ]
  }
]
const SPEED = 0.3 // the days that pass in one second
// When the page opens, in milliseconds: the star begins, then one plot after the other, then the text.
const STAR = 350,
  PLOTS = 500,
  NEXT = 110,
  TEXT = 2000
const still = matchMedia('(prefers-reduced-motion: reduce)').matches

export async function planets(hero) {
  const stage = hero.querySelector('.stage'),
    canvas = hero.querySelector('canvas'),
    note = hero.querySelector('.status > span')
  const [recorded, light] = await Promise.all([
    fetch('figs/planets.json').then(r => r.json()),
    load('figs/stars.bin')
      .then(b => new Float32Array(b.buffer))
      .catch(() => new Float32Array(12 * N).fill(1))
  ]) // without the file, the views show their pictures
  const stars = makeStars(recorded.planets, light),
    born = performance.now(),
    text = makeText(hero, born)
  let begin = born,
    written = text(Infinity),
    ink = 0 // when the opening began, when the text starts, and how visible the text in the plots is

  let failed = false
  const pictures = () => {
    const { name, pictures = name } = LAYOUTS.find(l => l.name === hero.dataset.layout)
    if (hero.dataset.pictures === pictures) return
    hero.dataset.pictures = pictures
    for (const id of drawn)
      tiles.body(id).innerHTML = ['light', 'dark']
        .map(t => `<img class="${t}" loading="lazy" src="figs/planets-${pictures}-${id}-${t}.webp" alt="">`)
        .join('')
  }

  // What the views share. `to` is the day where the mouse holds the time, and `holder` the view that holds it.
  let figure = null,
    sweep = null,
    stale = true
  const s = {
    stars,
    star: stars[2],
    period: stars[2].period,
    now: stars[2].start - 0.75,
    to: null,
    holder: null,
    speed: SPEED,
    clock: 0,
    dark: false,
    still,
    choose(star) {
      s.star = star
      views.tree.chosen?.()
      if (still) s.period = star.period
      else sweep = { from: s.period, to: star.period, at: performance.now() }
      s.changed()
    },
    fold(period) {
      sweep = null
      s.period = period
      s.changed()
    },
    hold(view, day) {
      if (view === 'disc') {
        const turns = day > DAYS ? -1 : day < 0 ? 1 : 0
        if (turns) {
          day += turns * around()
          s.now += turns * around()
        }
      }
      s.holder = view
      s.to = Math.min(DAYS, Math.max(0, day))
      s.wake()
    },
    /** Let the time go. If the planet was thrown, it goes on as fast as it was, and slows down. */
    release(thrown = false) {
      s.holder = s.to = null
      if (!thrown) s.speed = SPEED
      s.wake()
    },
    go(days) {
      s.now = Math.min(DAYS, Math.max(0, s.now + days))
      s.wake()
    },
    changed() {
      stale = true
      s.wake()
    },
    wake() {
      if (figure && !asked) {
        asked = true
        requestAnimationFrame(frame)
      }
    }
  }
  // As many whole orbits as fit into the measured days. When the time reaches the last day, it goes back by this, so that the planet doesn't jump.
  const around = () => Math.floor(DAYS / s.star.period) * s.star.period

  // Change the plots of the figure, as Julia would.
  const plot = id => figure.plots.get(recorded.ids[id]),
    scene = id => figure.scenes.get(recorded.ids['scene:' + id])
  const area = id => {
    const r = tiles.rect(id)
    return r ? [r[0], stage.clientHeight - r[1] - r[3], r[2], r[3]] : [0, 0, 1, 1]
  }
  const pen = {
    points(id, values) {
      const p = plot(id)
      p.primitive.positions = floats(values)
      return { plot: p, points: values }
    },
    square: (id, x, y) => pen.points(id, new Float32Array([x, y, 0])),
    mesh(id, positions, faces, colors) {
      const p = plot(id)
      p.primitive.positions = floats(positions)
      p.primitive.normals = null
      p.primitive.faces = {
        dtype: 'u32',
        len: faces.length,
        bytes: new Uint8Array(faces.buffer, faces.byteOffset, faces.byteLength)
      }
      if (colors) p.primitive.colors = { kind: 'per_vertex_rgba', data: floats(colors) }
      return p
    },
    /** Dots that each have a size in pixels and a colour. */
    dots(id, positions, sizes, colors) {
      const p = plot(id),
        scale = new Float32Array(2 * sizes.length),
        offset = scale.map((_, k) => -sizes[k >> 1] / 2),
        each = data => ({ kind: 'buffer', value: { stride: 2, data: floats(data) } })
      scale.forEach((_, k) => {
        scale[k] = sizes[k >> 1]
      })
      Object.assign(p.primitive, {
        positions: floats(positions),
        quad_scale: each(scale),
        quad_offset: each(offset),
        colors: { kind: 'per_vertex_rgba', data: floats(colors) }
      })
      return p
    },
    camera: (id, limits) => flat(scene(id), limits, area(id)),
    size: id => area(id).slice(2),
    title: (id, text) => tiles.title(id, text)
  }
  const paint = view =>
    view.colors.flatMap(([ids, name, alpha = 1]) =>
      ids
        .split(' ')
        .flatMap(id => [id, id + '2'])
        .map(plot)
        .filter(Boolean)
        .map(p => {
          p.primitive.colors = { kind: 'uniform', rgba: color(name, alpha * (ids.includes('ticks') ? ink : 1)) }
          return p
        })
    )

  const views = makeViews(s, pen)
  const drawn = Object.keys(views).filter(id => views[id].draw),
    opens = {} // when each view begins to draw itself
  const begins = id => begin + (id === 'disc' ? STAR : PLOTS + NEXT * (tiles?.order(id) ?? 0))
  const tiles = makeTiles(stage, { intro: { element: hero.querySelector('.intro') }, ...views }, LAYOUTS, opened => {
    for (const id of opened) opens[id] = Math.max(performance.now(), begins(id)) // a view that is shown later starts at once
    figure?.resize(stage.clientWidth, stage.clientHeight)
    s.changed()
    if (failed) pictures()
  })
  tiles.arrange()
  for (const [id, view] of Object.entries(views)) view.start(tiles.body(id))

  // Draw a frame only when something moves.
  let visible = true,
    last = 0,
    asked = false
  const frame = time => {
    asked = false
    if (!stage.clientWidth) return
    const dt = Math.min(0.05, (time - last) / 1000)
    last = time
    const was = s.now
    if (!still) s.clock += dt
    if (s.to !== null) {
      s.now += (s.to - s.now) * (still ? 1 : 1 - Math.exp(-(s.holder === 'disc' ? 30 : 14) * dt))
      if (dt) s.speed += (Math.min(6, Math.max(-6, (s.now - was) / dt)) - s.speed) * 0.25
    } else if (!still) {
      s.speed += (SPEED - s.speed) * (1 - Math.exp(-1.1 * dt))
      s.now += s.speed * dt
    }
    if (s.now > DAYS) s.now -= around()
    else if (s.now < 0) s.now += around()
    if (sweep) {
      const u = Math.min(1, Math.max(0, time - sweep.at) / 1500),
        e = 1 - (1 - u) ** 4
      if (u) {
        s.period = u === 1 ? sweep.to : sweep.from * (sweep.to / sweep.from) ** e
        stale = true
      }
      if (u === 1) sweep = null
    }
    const changes = [],
      redraw = stale
    stale = false
    if (redraw) {
      s.dark = document.documentElement.dataset.look === 'dark'
      const ground = color('--ground'),
        root = figure.scenes.get(recorded.ids.root)
      root.background = ground
      root.viewport = [0, 0, ...figure.size]
      root.camera.resolution = figure.size
      changes.push(root)
      for (const id of drawn) {
        scene(id).background = ground
        if (!tiles.rect(id)) {
          scene(id).viewport = [0, 0, 1, 1]
          changes.push(scene(id))
        }
      }
    }
    const before = ink
    ink = still ? 1 : Math.min(1, Math.max(0, (time - written) / 400))
    let opening = ink < 1
    for (const id of drawn)
      if (tiles.rect(id)) {
        const view = views[id],
          u = still ? 1 : Math.min(1, Math.max(0, (time - opens[id]) / 1000 / view.opening))
        if (redraw || ink !== before || view.at !== u) changes.push(...paint(view), ...view.draw(u))
        view.at = u
        opening ||= u < 1
        changes.push(...(view.move?.(u, dt) ?? []))
      }
    figure.send(changes)
    figure.draw()
    if ((visible && !still) || opening || stale || sweep || (s.to !== null && Math.abs(s.to - s.now) > 0.002)) s.wake()
  }

  new IntersectionObserver(([e]) => {
    visible = e.isIntersecting
    s.wake()
  }).observe(stage)
  addEventListener('themechange', () => s.changed())
  try {
    figure = await openFigure(canvas, 'figs/planets.bin')
    begin = Math.max(born, performance.now() - STAR)
    written = text(begin + TEXT)
    for (const id of drawn) opens[id] = begins(id)
    tiles.arrange()
    // The orbits are first folded by a wrong period. When they are drawn, the right one lines up the dips.
    if (!still) {
      s.period = 1.9
      sweep = { from: 1.9, to: s.star.period, at: (tiles.rect('orbit') ? opens.orbit : 0) + 1000 * views.orbit.opening }
      s.changed()
    }
    requestAnimationFrame(() =>
      requestAnimationFrame(() => {
        hero.classList.add('live')
        hero.dataset.loaded = Math.round(performance.now() - born)
      })
    )
  } catch (error) {
    if (error.message !== 'no WebGPU') console.error(error)
    note.textContent =
      error.message === 'no WebGPU' ? 'No WebGPU, so these are pictures' : 'The viewer did not load, so these are pictures'
    failed = true
    hero.classList.add('picture')
    pictures()
    text(performance.now() + 1500)
  }
}
