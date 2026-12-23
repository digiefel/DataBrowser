// The wind of the star: dots that run outwards along lines. Each line is a thread held by its foot at the edge of the star. It bends as
// the star turns, gives way to the mouse, and swings back when the mouse is gone. A movement travels along the thread and, less
// strongly, to the threads beside it. Lengths are in radii of the star, which is a disc around (0, 0).
//
//     star ▐●──●──●──●──●──●──    `rest`: where the points of a thread belong
//          ▐●──●──●╲
//     foot ▲        ╲●──●──●──    `rest + moved`: where they are while the mouse pushes them
import { noise } from './star.js'

const RAYS = 56,
  DOTS = 66,
  STEP = 0.058 // the threads, the dots on each, and the distance between two dots
const FOOT = 0.97 // the feet are just below the edge of the star, so that the dots come out from under it
const PULL = 9,
  CALM = 3 // how strongly a point goes back to its place, and how fast it comes to rest
const ALONG = (2.3 / STEP) ** 2,
  ACROSS = 7 // how strongly a point follows its neighbours on the thread, and those on the threads beside it
const WIDE = 0.4,
  PUSH = 17,
  TAKE = 5.5 // the mouse: the width of its effect, how strongly it pushes the threads aside, and how strongly it takes them along

export function makeWind() {
  const row = 2 * (DOTS + 1),
    zeros = () => new Float32Array(RAYS * row) // x and y of each point, one thread after the other, each from its foot
  const rest = zeros(),
    moved = zeros(),
    speed = zeros(),
    force = zeros()

  /** Move the threads by `dt` seconds. The mouse is at `mouse` and came from `last`; `null` means that it is elsewhere. */
  const move = (dt, t, seed, mouse, last) => {
    const vx = mouse && last ? mouse[0] - last[0] : 0,
      vy = mouse && last ? mouse[1] - last[1] : 0,
      take = TAKE * Math.min(1, 0.35 / (Math.hypot(vx, vy) + 1e-6))
    for (let ray = 0, q = 0; ray < RAYS; ray++)
      for (let m = 0, angle = (2 * Math.PI * ray) / RAYS, c = Math.cos(angle), d = Math.sin(angle); m <= DOTS; m++, q += 2) {
        const r = FOOT + STEP * m,
          out = r - FOOT,
          bend =
            angle - 0.22 * out + 1.5 * Math.min(1, out * 0.9) * (noise(3 * c + 9, 3 * d + 9 + seed, r * 0.8 - t * 0.06) - 0.5)
        rest[q] = r * Math.cos(bend)
        rest[q + 1] = r * Math.sin(bend)
        force[q] = force[q + 1] = 0
        if (!mouse || !m) continue
        const dx = rest[q] + moved[q] - mouse[0],
          dy = rest[q + 1] + moved[q + 1] - mouse[1],
          d2 = (dx * dx + dy * dy) / (2 * WIDE * WIDE)
        if (d2 > 7) continue
        // Only push across the thread: a push along it would draw its dots apart.
        const e = Math.exp(-d2),
          tx = rest[q] - rest[q - 2],
          ty = rest[q + 1] - rest[q - 1],
          long = Math.hypot(tx, ty),
          nx = -ty / long,
          ny = tx / long
        const push = (PUSH * e * (dx * nx + dy * ny)) / WIDE,
          pull = take * e * (vx * nx + vy * ny)
        force[q] = push * nx
        force[q + 1] = push * ny
        speed[q] += pull * nx
        speed[q + 1] += pull * ny
      }
    for (let n = Math.ceil(dt / 0.017), h = dt / n, slower = Math.exp(-CALM * h); n > 0; n--) {
      for (let ray = 0; ray < RAYS; ray++) {
        const at = ray * row,
          before = (((ray + RAYS - 1) % RAYS) - ray) * row,
          after = (((ray + 1) % RAYS) - ray) * row
        for (let q = at + 2; q < at + row; q++) {
          // the foot, at `at`, never moves, and the other end is free
          const p = moved[q],
            next = q + 2 < at + row ? moved[q + 2] : p
          speed[q] =
            slower *
            (speed[q] +
              h *
                (force[q] -
                  PULL * p +
                  ALONG * (moved[q - 2] + next - 2 * p) +
                  ACROSS * (moved[q + before] + moved[q + after] - 2 * p)))
        }
      }
      for (let q = 0; q < moved.length; q++) moved[q] += h * speed[q]
    }
  }

  /** `planet` is [x, y, size]. `open` goes from 0 to 1 while the view opens, and the threads grow out of the star. `ink` is the colour of
      the dots and `pixel` the length of a pixel. Returns the dots, with a size in pixels and a colour for each, and a few open squares
      that go along. The dots get smaller and fainter with the distance from the star, and stand out where the mouse moves them. */
  const draw = (t, [ax, ay, size], open, [red, green, blue], pixel) => {
    const places = [],
      sizes = [],
      colors = [],
      squares = [],
      shift = (t * 0.5) % 1
    const place = (ray, m) => {
      // `m` is the distance from the foot in steps, and the planet pushes the thread aside, but not its foot
      const k = m | 0,
        p = m - k,
        q = ray * row + 2 * k,
        u = moved[q] + p * (moved[q + 2] - moved[q]),
        v = moved[q + 1] + p * (moved[q + 3] - moved[q + 1])
      const x = rest[q] + p * (rest[q + 2] - rest[q]) + u,
        y = rest[q + 1] + p * (rest[q + 3] - rest[q + 1]) + v
      const dx = x - ax,
        dy = y - ay,
        d = Math.hypot(dx, dy) + 1e-6,
        away = (Math.min(1, m / 8) * size * Math.exp((-d * d) / (5 * size * size))) / d
      return [x + dx * away, y + dy * away, u * u + v * v]
    }
    // The threads leave the star one after the other, in an order that looks random.
    const length = ray => DOTS * Math.min(1, Math.max(0, (open - 0.55 * (((ray * 29) % RAYS) / RAYS)) / 0.45))
    for (let ray = 0; ray < RAYS; ray++)
      for (let k = 0; k < length(ray); k++) {
        const m = k + shift,
          [x, y, d2] = place(ray, m),
          near = Math.exp(-m / 22),
          strong = near + (1 - near) * (1 - Math.exp(-d2 * 30))
        places.push(x, y, 0)
        sizes.push(1.4 + strong)
        colors.push(red, green, blue, (0.5 + 0.5 * strong) * Math.min(1, (DOTS - m) / 10))
      }
    for (let k = 0; k < 9; k++) {
      const m = 3 + ((k * 16.3 + t * 0.5) % 52),
        ray = k * 6 + 2,
        [x, y] = place(ray, m),
        a = t * 0.3 + k,
        s = 4.2 * pixel,
        c = Math.cos(a) * s,
        d = Math.sin(a) * s,
        q = [
          [c, d],
          [-d, c],
          [-c, -d],
          [d, -c]
        ]
      if (m < length(ray))
        for (let i = 0; i < 4; i++) squares.push(x + q[i][0], y + q[i][1], 0, x + q[(i + 1) % 4][0], y + q[(i + 1) % 4][1], 0)
    }
    if (!sizes.length) {
      places.push(99, 99, 0)
      sizes.push(1)
      colors.push(0, 0, 0, 0)
    }
    return [
      ...[places, sizes, colors].map(v => Float32Array.from(v)),
      Float32Array.from(squares.length ? squares : [99, 99, 0, 99, 99, 0])
    ]
  }
  return { move, draw }
}
