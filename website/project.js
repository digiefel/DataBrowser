// The project "Planets" of the DataBrowser page: 12 made-up stars, each with a planet, and the calculations that a scientist
// would do with them. Julia made up the stars and their brightness with the same formulas; nothing here draws.
export const TAU = 2 * Math.PI,
  DAYS = 27,
  PER_DAY = 48,
  N = DAYS * PER_DAY // each star was measured every half hour for 27 days
export const FROM = 1.2,
  TO = 5,
  STEPS = 700 // the periods to try, in days
export const at = period => Math.log(period / FROM) / Math.log(TO / FROM) // the place of a period between them, from 0 to 1
const HEAT = [1, 0, 1, 2, 3, 0, 1, 2, 3, 1, 0, 2] // from a cool, red star (0) to a hot, blue one (3)

export const makeStars = (planets, light) =>
  planets.map((p, n) => ({
    ...p,
    n,
    name: 'Star ' + String(n + 1).padStart(2, '0'),
    heat: HEAT[n],
    light: light.subarray(n * N, (n + 1) * N)
  }))

/** Each value of `light` divided by the median of the `width` values around it. The values near it stay sorted in `near`, so that
    a step to the next value adds one and takes one out. */
export const smooth = (light, width) => {
  const out = new Float32Array(N),
    near = [],
    half = Math.round(width / 2)
  const place = v => {
    let a = 0,
      b = near.length
    while (a < b) {
      const m = (a + b) >> 1
      if (near[m] < v) a = m + 1
      else b = m
    }
    return a
  }
  for (let k = 0; k < half; k++) near.splice(place(light[k]), 0, light[k])
  for (let i = 0; i < N; i++) {
    if (i + half < N) near.splice(place(light[i + half]), 0, light[i + half])
    if (i - half > 0) near.splice(place(light[i - half - 1]), 1)
    out[i] = light[i] / near[near.length >> 1]
  }
  return out
}
/** The brightness of a star without its slow changes: each value divided by the median of one day around it. */
export const flatten = star => (star.flat ??= smooth(star.light, PER_DAY))

/** How clearly the planet shows when the brightness is folded by `period`. */
const clarity = (star, period) => {
  const parts = Math.round(period / 0.15),
    sum = new Float64Array(parts),
    count = new Uint16Array(parts),
    values = flatten(star)
  for (let i = 0; i < N; i++) {
    const k = Math.min(Math.floor(parts * ((i / PER_DAY / period) % 1)), parts - 1)
    sum[k] += 1 - values[i]
    count[k]++
  }
  return Math.max(...sum.map((s, k) => s / Math.sqrt(Math.max(count[k], 1))))
}
/** The points of a curve that shows the clarity for each period. */
export const search = star =>
  (star.curve ??= (() => {
    const values = Array.from({ length: STEPS + 1 }, (_, k) => clarity(star, FROM * (TO / FROM) ** (k / STEPS)))
    const k = Math.round(STEPS * at(star.period))
    values[k] = Math.max(values[k], clarity(star, star.period))
    const top = Math.max(...values),
      points = new Float32Array(3 * values.length)
    values.forEach((v, k) => points.set([k / STEPS, 0.24 + (0.84 * v) / top, 0], 3 * k))
    return points
  })())

/** The planet at the time `t`, in radii of the star. We look at its orbit from slightly above, and `depth` points towards us. */
export const planetAt = (star, t) => {
  const a = (TAU * (t - star.start)) / star.period
  return {
    angle: a,
    x: star.orbit * Math.sin(a),
    y: -star.height * Math.cos(a),
    depth: star.orbit * Math.cos(a),
    front: Math.cos(a) > 0
  }
}

/** The slow changes of the brightness, from spots that turn with the star. */
export const slowly = (star, t) => 1 + star.spots * Math.sin((TAU * t) / star.turn + star.offset)

/** The brightness at the time `t`: the slow changes, minus the light that the planet hides, which is where the two discs overlap. */
export const brightness = (star, t) => {
  const { x, y, front } = planetAt(star, t),
    z = Math.hypot(x, y),
    r = star.radius,
    one = v => Math.min(1, Math.max(-1, v))
  const covered =
    !front || z >= 1 + r
      ? 0
      : z <= 1 - r
        ? Math.PI * r * r
        : r * r * Math.acos(one((z * z + r * r - 1) / (2 * z * r))) +
          Math.acos(one((z * z + 1 - r * r) / (2 * z))) -
          Math.sqrt(Math.max(0, (-z + r + 1) * (z + r - 1) * (z - r + 1) * (z + r + 1))) / 2
  return slowly(star, t) - (covered / Math.PI) * (1 - 0.6 * (1 - Math.sqrt(Math.max(0, 1 - Math.min(z, 1) ** 2))))
}
