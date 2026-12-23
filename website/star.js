// The drawing of a star, computed for each frame and drawn by WgpuMakie: a disc of square dots that shows the churning
// surface, dark spots and a glow. Lengths are in radii of the star, and the star is a disc around (0, 0), seen from the front.
//
//     noise on the turning sphere, on a grid  ──▶ height ─┐
//     (mouse and planet move the surface along)           ├─▶ size and colour of each dot ──▶ mesh "fill"
//     a second noise, where it is highest     ──▶ spots  ─┘
//     a third noise around the edge           ──▶ glow   ──▶ dots that become smaller outwards, in the same mesh
const CELL = 4,
  GLOW = 0.35 // the distance between two dots in pixels, and how far the glow can reach
// The dots on a light page and on a dark one, where the same star looks stronger: their size and opacity, and how much
// the churning surface changes their size and their colour.
const LIGHT = { size: 0.92, alpha: 0.86, swing: 0.13, warmth: 0.25 },
  DARK = { size: 0.74, alpha: 0.8, swing: 0.07, warmth: 0.35 }

const lattice = Float32Array.from({ length: 4096 }, (_, i) => {
  const v = Math.sin(i * 127.1 + 11.7) * 43758.5453
  return v - Math.floor(v)
})
/** Smooth noise in 3D, from 0 to 1. */
export function noise(x, y, z) {
  const i = Math.floor(x),
    j = Math.floor(y),
    k = Math.floor(z)
  x -= i
  y -= j
  z -= k
  const u = x * x * (3 - 2 * x),
    v = y * y * (3 - 2 * y),
    w = z * z * (3 - 2 * z),
    at = i * 73 + j * 179 + k * 283
  const a = lattice[at & 4095],
    b = lattice[(at + 73) & 4095],
    c = lattice[(at + 179) & 4095],
    d = lattice[(at + 252) & 4095]
  const e = lattice[(at + 283) & 4095],
    f = lattice[(at + 356) & 4095],
    g = lattice[(at + 462) & 4095],
    h = lattice[(at + 535) & 4095]
  const p = a + (b - a) * u,
    q = c + (d - c) * u,
    r = e + (f - e) * u,
    s = g + (h - g) * u,
    m = p + (q - p) * v
  return m + (r + (s - r) * v - m) * w
}

/** A star on a grid of `n` × `n` points. */
export function makeStar(n) {
  const SIDE = 1.03,
    h = (2 * SIDE) / (n - 1),
    size = n * n
  const height = new Float32Array(size),
    spots = new Float32Array(size),
    inside = new Uint8Array(size)
  // `push` is how the surface moves now, and `moved` how far each point of it came from where it was.
  let pushX = new Float32Array(size),
    pushY = new Float32Array(size),
    movedX = new Float32Array(size),
    movedY = new Float32Array(size),
    nextX = new Float32Array(size),
    nextY = new Float32Array(size)
  let stirred = 0
  const X = i => -SIDE + h * i
  for (let j = 0; j < n; j++)
    for (let i = 0; i < n; i++) {
      const at = j * n + i,
        r = Math.hypot(X(i), X(j))
      inside[at] = r < 1 + 1.5 * h ? 1 : 0
    }

  // Something passes at (x, y) with the speed (vx, vy). It takes the surface along, which flows back at its sides, as water does around a spoon.
  function stir(x, y, vx, vy, width) {
    const speed = Math.hypot(vx, vy)
    if (speed < 1e-4 || Math.hypot(x, y) > 1 + 3 * width) return
    if (speed > 5) {
      vx *= 5 / speed
      vy *= 5 / speed
    }
    const reach = 3 * width,
      from = v => Math.max(0, Math.floor((v - reach + SIDE) / h)),
      to = v => Math.min(n - 1, Math.ceil((v + reach + SIDE) / h)),
      w2 = width * width
    for (let j = from(y); j <= to(y); j++)
      for (let i = from(x); i <= to(x); i++) {
        const dx = X(i) - x,
          dy = X(j) - y,
          e = Math.exp(-(dx * dx + dy * dy) / (2 * w2)),
          turn = (vx * dy - vy * dx) / w2,
          at = j * n + i
        pushX[at] += e * (vx - turn * dy)
        pushY[at] += e * (vy + turn * dx)
      }
    stirred = 1
  }
  function flow(dt) {
    if (stirred < 0.004) return
    stirred *= Math.exp(-dt / 5)
    const slow = Math.exp(-dt / 1.1),
      back = Math.exp(-dt / 3.2),
      s = dt / h
    for (let j = 1; j < n - 1; j++)
      for (let i = 1; i < n - 1; i++) {
        const at = j * n + i
        if (!inside[at]) continue
        const u = pushX[at],
          v = pushY[at]
        let x = i - u * s,
          y = j - v * s
        x = x < 0 ? 0 : x > n - 1.001 ? n - 1.001 : x
        y = y < 0 ? 0 : y > n - 1.001 ? n - 1.001 : y
        const a = x | 0,
          b = y | 0,
          p = x - a,
          q = y - b,
          k = b * n + a,
          w0 = (1 - p) * (1 - q),
          w1 = p * (1 - q),
          w2 = (1 - p) * q,
          w3 = p * q
        nextX[at] = back * (movedX[k] * w0 + movedX[k + 1] * w1 + movedX[k + n] * w2 + movedX[k + n + 1] * w3 + u * dt)
        nextY[at] = back * (movedY[k] * w0 + movedY[k + 1] * w1 + movedY[k + n] * w2 + movedY[k + n + 1] * w3 + v * dt)
        pushX[at] = u * slow
        pushY[at] = v * slow
      }
    ;[movedX, nextX] = [nextX, movedX]
    ;[movedY, nextY] = [nextY, movedY]
  }

  /** The drawing at the time `t`, in seconds, of the star number `seed`, turned by `spin`. `ink` holds the colours of the edge,
      of the brightest parts and of the spots, and `pixel` the length of a pixel. While `open` goes from 0 to 1, the dots appear from the middle outwards. On a dark page, `ink` has no colour for the spots, and their dots are smaller instead. */
  function draw(t, seed, spin, [cool, hot, spot], pixel, open = 1) {
    const style = spot ? LIGHT : DARK,
      cs = Math.cos(spin),
      sn = Math.sin(spin),
      far = 40 + 17 * seed,
      slow = t * 0.05
    for (let j = 0; j < n; j++)
      for (let i = 0; i < n; i++) {
        const at = j * n + i
        if (!inside[at]) {
          height[at] = 0.5
          spots[at] = 0
          continue
        }
        let x = X(i) - movedX[at],
          y = X(j) - movedY[at],
          q = x * x + y * y
        if (q > 0.998) {
          const k = Math.sqrt(0.998 / q)
          x *= k
          y *= k
          q = 0.998
        }
        const z = Math.sqrt(1 - q),
          px = (x * cs + z * sn) * 1.7 + far,
          pz = (z * cs - x * sn) * 1.7 + far,
          py = y * 1.9 + far
        // Each noise moves the point at which the next one is read, so that the surface looks like a fluid.
        const a = noise(px * 1.3, py * 1.3 + slow, pz * 1.3),
          b = noise(px * 1.3 + 31, py * 1.3, pz * 1.3 - slow)
        const wx = px + 1.5 * (a - 0.5),
          wy = py + 1.5 * (b - 0.5),
          wz = pz + 1.2 * (a - b)
        const c = noise(wx * 2.1 + 7, wy * 2.1 - slow, wz * 2.1),
          d = noise(wx * 2.1, wy * 2.1 + 19, wz * 2.1 + slow)
        const vx = wx + 1.1 * (c - 0.5),
          vy = wy + 0.9 * (d - 0.5),
          vz = wz + 1.1 * (d - c)
        height[at] = 0.58 * noise(vx * 2.2, vy * 2.2, vz * 2.2) + 0.42 * noise(vx * 6 + 3, vy * 6, vz * 6)
        spots[at] = noise(px * 1.5 + 60, py * 1.5, pz * 1.5) + 0.16 * (d - 0.5)
      }
    const reach = 1.8 * open,
      step = CELL * pixel,
      most = Math.ceil((1 + GLOW) / step),
      positions = [],
      colors = [],
      faces = [],
      within = v => Math.min(1, Math.max(0, v))
    for (let j = -most; j <= most; j++)
      for (let i = -most; i <= most; i++) {
        const x = i * step,
          y = j * step,
          r = Math.hypot(x, y)
        if (r > 1 + GLOW || r > reach) continue
        let big,
          warm = 0,
          spotted = 0
        if (r < 0.992) {
          const a = (x + SIDE) / h,
            b = (y + SIDE) / h,
            u = a % 1,
            v = b % 1,
            at = (b | 0) * n + (a | 0)
          const between = values =>
            (values[at] * (1 - u) + values[at + 1] * u) * (1 - v) + (values[at + n] * (1 - u) + values[at + n + 1] * u) * v
          const up = 2 * within(0.5 + (between(height) - 0.5) / 0.28) - 1,
            z = Math.sqrt(1 - r * r) // the middle of a star is brighter than its edge
          spotted = within((between(spots) - 0.82) / 0.07)
          big = (0.72 + style.swing * up - 0.2 * (1 - z)) * (spot ? 1 : 1 - 0.45 * spotted)
          warm = within(z - 0.1 + style.warmth * up)
        } else {
          const angle = Math.atan2(y, x),
            flame = noise(3.2 * Math.cos(angle) + 5 + seed, 3.2 * Math.sin(angle) + 5, r * 2.2 - t * 0.25)
          big = 0.42 * (1 - (r - 1) / (GLOW * (0.1 + 1.6 * Math.max(0, flame - 0.2))))
        }
        const half = (within(big) * within((reach - r) / 0.45) * style.size * step) / 2,
          k = positions.length / 3
        if (half < 0.22 * pixel) continue
        const color = [0, 1, 2].map(q => {
          const c = cool[q] + (hot[q] - cool[q]) * warm
          return spot ? c + (spot[q] - c) * spotted : c
        })
        color.push(style.alpha)
        positions.push(x - half, y - half, 0, x + half, y - half, 0, x + half, y + half, 0, x - half, y + half, 0)
        colors.push(...color, ...color, ...color, ...color)
        faces.push(k, k + 1, k + 2, k, k + 2, k + 3)
      }
    return { positions: Float32Array.from(positions), colors: Float32Array.from(colors), faces: Uint32Array.from(faces) }
  }
  return {
    n,
    stir,
    flow,
    draw,
    still() {
      stirred = 0
    }
  }
}
