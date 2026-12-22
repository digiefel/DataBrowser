# python3 patch.py <page>: change a copy of the website draft so that bench.js can time its steps
import sys, pathlib
d = pathlib.Path(sys.argv[1])
def change(name, *pairs):
    p = d / name; s = p.read_text()
    for a, b in pairs:
        assert s.count(a) == 1, (name, a, s.count(a)); s = s.replace(a, b)
    p.write_text(s)
change('attractor.js',
  ("const COUNT = 120000,", "const Q = new URLSearchParams(location.search), COUNT = +Q.get('count') || 120000, CHUNK = +Q.get('chunk') || 0,"),
  ("const [p, speed] = trajectories(now.a, now.d),", "const t0 = performance.now(), [p, speed] = trajectories(now.a, now.d); T.solve = performance.now() - t0; const"),
  ("const still = matchMedia('(prefers-reduced-motion: reduce)').matches", "const still = !new URLSearchParams(location.search).has('watch')"),
  ("  const wake = () => { if (!asked) { asked = true; requestAnimationFrame(frame) } }",
   "  let skipped = 0; const every = +Q.get('every') || 1, next = t => { if (++skipped % every) requestAnimationFrame(next); else { T.frames = (T.frames ?? 0) + 1; frame(t) } }\n  const wake = () => { if (!asked) { asked = true; requestAnimationFrame(next) } }"),
  ("    set('points', shape.points.subarray(0, 3 * count)); points.primitive.colors = { kind: 'per_vertex_scalar', data: floats(shape.speed.subarray(0, count)) }",
   """    const size = CHUNK || count
    for (let k = 0; k * size < count; k++) {
      const p = clone(k), from = k * size, to = Math.min(count, from + size)
      p.primitive.positions = floats(shape.points.subarray(3 * from, 3 * to)); p.primitive.colors = { kind: 'per_vertex_scalar', data: floats(shape.speed.subarray(from, to)) }
    }"""),
  ("  // The element .grab is", """  // With ?chunk=n, plots of n points each: the viewer thins out a plot of more than 200,000 points.
  const clones = [points]
  const clone = k => (clones[k] ??= { ...points, id: points.id + 1000n * BigInt(k), primitive: { ...points.primitive } })
  globalThis.bench = { step(drag) { turn += .01; if (drag) { now.a += 1e-3 * (bench.n++ % 2 ? 1 : -1); changed.points = true } frame(performance.now()) }, n: 0, size: () => figure.size }

  // The element .grab is"""),
  ("messages.push(...['floor', 'box', 'points', 'corners'].map(name => figure.plots.get(ids[name])))", "messages.push(...['floor', 'box', 'points', 'corners'].map(name => figure.plots.get(ids[name])), ...clones.slice(1))"),
  ("    glide(dt)\n", "    if (!bench.n) glide(dt)\n"),
  ("export async function attractor(hero) {", "const T = globalThis.T = {}\nexport async function attractor(hero) {"),
)
# With ?lines=w, the trajectories are lines of width w instead of points.
change('attractor.js',
  ("  const clones = [points]\n", "  const clones = [points], asLines = +Q.get('lines')\n"),
  ("    const size = CHUNK || count\n", '''    if (asLines) { // the trajectories as lines, with a gap after each, instead of the points
      const each = COUNT / 100, xyz = new Float32Array(3 * (count + 100)), speed = new Float32Array(count + 100)
      for (let k = 0, n = 0; k < 100; k++, n++) for (let i = 0; i <= each; i++, n += i <= each) { const last = i === each, from = Math.floor(k * each) + i; for (let c = 0; c < 3; c++) xyz[3 * n + c] = last ? NaN : shape.points[3 * from + c]; speed[n] = last ? NaN : shape.speed[from] }
      const box = figure.plots.get(ids.box)
      clones[1] = { ...box, id: box.id + 5000n, primitive: { ...box.primitive, is_segments: false, positions: floats(xyz), colors: { kind: 'per_vertex_scalar', data: floats(speed) }, colormap: points.primitive.colormap, linewidth: { ...box.primitive.linewidth, value: +Q.get('lines') } } }
      points.primitive.positions = floats(shape.points.subarray(0, 3)); points.primitive.colors = { kind: 'per_vertex_scalar', data: floats(shape.speed.subarray(0, 1)) }
      return
    }
    const size = CHUNK || count
'''),
)
change('figure.js',
  ("if (messages.length) drawing.apply_message_bytes(encode({ op: 'batch', messages }))",
   "const t0 = performance.now(), bytes = encode({ op: 'batch', messages }), t1 = performance.now(); drawing.apply_message_bytes(bytes); T.encode = t1 - t0; T.apply = performance.now() - t1; T.bytes = bytes.length"),
  ("draw: () => { drawing.render_frame(); drawing.drain_outbound_bytes() }",
   "draw: () => { T.api = 0; const t0 = performance.now(); drawing.render_frame(); T.render = performance.now() - t0; drawing.drain_outbound_bytes() }"),
)
change('figure.js', ("const ratio = Math.min(devicePixelRatio, 2)", "const ratio = +new URLSearchParams(location.search).get('dpr') || Math.min(devicePixelRatio, 2)"))
change('index.html', ("</body>", '<script src="bench.js"></script></body>') )
s = (d / 'index.html').read_text(); i = s.index('<script'); (d / 'index.html').write_text(s[:i] + '<script src="gpu.js"></script>' + s[i:])
