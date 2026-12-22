// The 3D view of the example "Wafer". `WAFER` is the file mods/wafer.html of that project, which draws the view in DataBrowserLive and
// on this page.

/** The dies on the wafer: the column, the row, the threshold voltage of the transistor, and log10 of its current while it is off. */
export const DIES = [
  [1, 4, 0.631, -12.07], [1, 5, 0.63, -12.47], [1, 6, 0.633, -12.53], [1, 7, 0.648, -12.55], [1, 8, 0.672, -12.76],
  [2, 3, 0.613, -12.31], [2, 4, 0.599, -12.48], [2, 5, 0.57, -11.96], [2, 6, 0.57, -12.46], [2, 7, 0.589, -12.12],
  [2, 8, 0.615, -12.34], [2, 9, 0.637, -12.46], [3, 2, 0.57, -12.06], [3, 3, 0.563, -12.37], [3, 4, 0.537, -12.19],
  [3, 5, 0.539, -12.41], [3, 6, 0.518, -12.35], [3, 7, 0.548, -12.91], [3, 8, 0.577, -12.46], [3, 9, 0.593, -12.38],
  [3, 10, 0.633, -12.13], [4, 1, 0.586, -12.46], [4, 2, 0.54, -12.23], [4, 3, 0.523, -12.18], [4, 4, 0.478, -12.94],
  [4, 5, 0.485, -12.2], [4, 6, 0.503, -12.45], [4, 7, 0.493, -12.23], [4, 8, 0.552, -12.33], [4, 9, 0.568, -12.31],
  [4, 10, 0.599, -12.27], [4, 11, 0.656, -12.52], [5, 1, 0.562, -12.25], [5, 2, 0.525, -12.67], [5, 3, 0.506, -12.53],
  [5, 4, 0.478, -12.45], [5, 5, 0.471, -12.32], [5, 6, 0.472, -12.58], [5, 7, 0.394, -7.83], [5, 8, 0.501, -12.79],
  [5, 9, 0.54, -12.25], [5, 10, 0.568, -12.03], [5, 11, 0.648, -12.21], [6, 1, 0.548, -12.32], [6, 2, 0.504, -12.12],
  [6, 3, 0.48, -12.19], [6, 4, 0.471, -12.47], [6, 5, 0.459, -11.83], [6, 6, 0.447, -12.05], [6, 7, 0.369, -7.95],
  [6, 8, 0.39, -8.1], [6, 9, 0.536, -12.25], [6, 10, 0.573, -12.06], [6, 11, 0.623, -12.39], [7, 1, 0.536, -12.0],
  [7, 2, 0.511, -12.37], [7, 3, 0.468, -12.38], [7, 4, 0.469, -12.26], [7, 5, 0.448, -12.4], [7, 6, 0.441, -11.94],
  [7, 7, 0.464, -12.44], [7, 8, 0.401, -8.21], [7, 9, 0.518, -12.34], [7, 10, 0.565, -12.56], [7, 11, 0.621, -12.14],
  [8, 1, 0.557, -12.22], [8, 2, 0.524, -12.28], [8, 3, 0.475, -12.47], [8, 4, 0.479, -12.08], [8, 5, 0.458, -12.73],
  [8, 6, 0.459, -12.21], [8, 7, 0.473, -12.18], [8, 8, 0.494, -12.4], [8, 9, 0.426, -8.14], [8, 10, 0.571, -12.51],
  [8, 11, 0.617, -12.44], [9, 2, 0.535, -12.51], [9, 3, 0.494, -11.83], [9, 4, 0.48, -12.14], [9, 5, 0.471, -12.26],
  [9, 6, 0.475, -12.15], [9, 7, 0.484, -12.42], [9, 8, 0.517, -12.03], [9, 9, 0.531, -12.05], [9, 10, 0.494, -8.59],
  [10, 3, 0.518, -12.33], [10, 4, 0.506, -11.94], [10, 5, 0.491, -12.82], [10, 6, 0.503, -12.4], [10, 7, 0.512, -12.06],
  [10, 8, 0.541, -12.01], [10, 9, 0.579, -12.34], [11, 4, 0.543, -12.67], [11, 5, 0.517, -12.35], [11, 6, 0.561, -12.35],
  [11, 7, 0.543, -12.55], [11, 8, 0.582, -12.44]
]

export const WAFER = `<!doctype html>
<meta name="databrowser-view" content="Wafer">
<meta name="databrowser-state" content="{}">

<style>
  :root { color-scheme: light dark }
  body { margin: 0; overflow: hidden; background: light-dark(#ffffff, #15161a) }
  canvas { display: block; width: 100vw; height: 100vh; cursor: grab; touch-action: pan-y pinch-zoom }
</style>

<canvas id="canvas"></canvas>

<script>
  const { read, subscribe } = databrowser
  const VIRIDIS = [[68, 1, 84], [59, 82, 139], [33, 145, 140], [94, 201, 98], [253, 231, 37]]
  const still = matchMedia('(prefers-reduced-motion: reduce)').matches
  let dies = [], turn = 0.5, from

  // The place of each die on the wafer, and the two numbers that \`analyze\` found.
  subscribe('view/map/input/items', async () => {
    const { table } = await read('view/map/input/items', { columns: ['column', 'row', 'threshold', 'leakage'] })
    dies = table.map(die => ({ x: Number(die.column) - 6, y: 6 - Number(die.row), threshold: die.threshold, height: (Math.log10(die.leakage) + 13) / 2 }))
    if (still) draw()
  })

  // The colour of a threshold voltage, darker for a side of the box.
  function color(threshold, light) {
    const place = 4 * Math.min(1, Math.max(0, (threshold - 0.37) / 0.3)), k = Math.min(3, Math.floor(place))
    const mixed = VIRIDIS[k].map((c, i) => light * (c + (VIRIDIS[k + 1][i] - c) * (place - k)))
    return \`rgb(\${mixed})\`
  }

  // Draw a box for each die, which is higher the more current leaks through the transistor while it is off.
  function draw() {
    const width = canvas.width = innerWidth * devicePixelRatio, height = canvas.height = innerHeight * devicePixelRatio
    const context = canvas.getContext('2d'), size = Math.min(width / 13.5, height / 9.6)
    const [cos, sin] = [Math.cos(turn), Math.sin(turn)]
    const at = (x, y, z) => [width / 2 + size * (x * cos - y * sin), height * 0.6 + size * (0.52 * (x * sin + y * cos) - z)]
    const face = (points, fill) => {
      context.fillStyle = context.strokeStyle = fill
      context.beginPath()
      for (const point of points) context.lineTo(...at(...point))
      context.closePath()
      context.fill()
      context.stroke()
    }
    const round = z => Array.from({ length: 90 }, (_, k) => [6.1 * Math.cos(k * Math.PI / 45), 6.1 * Math.sin(k * Math.PI / 45), z])
    face(round(-0.18), '#8b929e')
    face(round(0), '#b9bfca')
    const depth = die => die.x * sin + die.y * cos, r = 0.36
    for (const { x, y, threshold, height: z } of dies.sort((a, b) => depth(a) - depth(b))) {
      const corners = [[x - r, y - r], [x + r, y - r], [x + r, y + r], [x - r, y + r]]
      corners.forEach(([ax, ay], k) => {
        const [bx, by] = corners[(k + 1) % 4], towards = (by - ay) * sin - (bx - ax) * cos
        if (towards > 0) face([[ax, ay, 0], [bx, by, 0], [bx, by, z], [ax, ay, z]], color(threshold, 0.55 + 0.3 * towards / 0.72))
      })
      face(corners.map(corner => [...corner, z]), color(threshold, 1))
    }
    if (still) return
    if (!from) turn += 0.003
    requestAnimationFrame(draw)
  }
  if (!still) draw()

  // The wafer turns with the mouse.
  canvas.onpointerdown = event => { from = [event.clientX, turn]; canvas.setPointerCapture(event.pointerId) }
  canvas.onpointermove = event => {
    if (!from) return
    turn = from[1] - (event.clientX - from[0]) / 150
    if (still) draw()
  }
  canvas.onpointerup = canvas.onpointercancel = () => { from = undefined }
</script>
`
