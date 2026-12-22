// Runs in the page: times each step of a frame, for turning and for dragging, then the pace of real frames.
addEventListener('load', async () => {
  const Q = new URLSearchParams(location.search), COUNT = +Q.get('count') || 120000, CHUNK = +Q.get('chunk') || 0, N = +Q.get('frames') || 40
  const middle = v => { const s = v.filter(x => x != null).sort((a, b) => a - b); return s.length ? +s[s.length >> 1].toFixed(2) : null }
  const high = v => { const s = [...v].sort((a, b) => a - b); return +s[Math.floor(.95 * (s.length - 1))].toFixed(2) }
  const post = body => fetch('/result', { method: 'POST', body: JSON.stringify(body) })
  if (Q.has('hold')) return
  if (Q.has('watch')) { // power.py opens the page this way: it turns by itself, and tells how many frames it draws
    setInterval(() => { fetch('/pace', { method: 'POST', body: JSON.stringify({ frames: T.frames ?? 0, at: performance.now(), size: globalThis.bench?.size(), visible: document.visibilityState }) }) }, 1000); return
  }
  try {
    for (let k = 0; !globalThis.bench || !document.querySelector('.live-figure.live, .live'); k++) { if (k > 300) throw new Error('the figure did not open'); await new Promise(r => setTimeout(r, 100)) }
    await new Promise(r => setTimeout(r, 500))
    const out = { count: COUNT, chunk: CHUNK, size: bench.size(), dpr: devicePixelRatio, agent: navigator.userAgent, visible: document.visibilityState, gpu: GPUINFO }
    for (const kind of ['turn', 'drag']) {
      const all = { solve: [], encode: [], apply: [], render: [], api: [], cpu: [], total: [], gpu: [] }
      for (let k = -5; k < N; k++) {
        GPUFRAMES.length = 0; T.solve = 0
        const t0 = performance.now(); bench.step(kind === 'drag'); const t1 = performance.now()
        await DEVICE.queue.onSubmittedWorkDone(); const t2 = performance.now(), gpu = await GPUFRAMES[0]
        if (k >= 0) { for (const n of ['solve', 'encode', 'apply', 'render', 'api']) all[n].push(T[n]); all.cpu.push(t1 - t0); all.total.push(t2 - t0); all.gpu.push(gpu) }
        await new Promise(r => { const c = new MessageChannel(); c.port1.onmessage = r; c.port2.postMessage(0) })
      }
      bench.step(kind === 'drag'); await fetch(`/shot/page-${COUNT}-${CHUNK}-${kind}`, { method: 'POST', body: document.querySelector('.sky canvas').toDataURL('image/jpeg', .85) })
      out[kind] = Object.fromEntries(Object.entries(all).map(([k, v]) => [k, middle(v)])); out[kind].bytes = T.bytes
      // Real frames, as fast as the browser asks for them.
      const at = []; await Promise.race([new Promise(done => { const f = t => { at.push(t); if (at.length > 1.5 * N) return done(); bench.step(kind === 'drag'); requestAnimationFrame(f) }; requestAnimationFrame(f) }), new Promise(r => setTimeout(r, 15000))])
      const gaps = at.slice(6).map((t, k) => t - at[k + 5])
      out[kind].interval = gaps.length ? middle(gaps) : null; out[kind].interval95 = gaps.length ? high(gaps) : null
      GPUFRAMES.length = 0
    }
    await post(out)
  } catch (e) { await post({ count: COUNT, chunk: CHUNK, error: String(e), agent: navigator.userAgent, visible: document.visibilityState }) }
  const next = await (await fetch('/next')).json(); if (next) location.replace(next)
  else document.title = 'done'
})
