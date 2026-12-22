// Times the graphics card and the calls that hand it data, by wrapping WebGPU before the viewer starts.
{
  const wrap = (type, name, make) => { const old = type.prototype[name]; type.prototype[name] = make(old) }
  const N = 32, info = globalThis.GPUINFO = {}
  let device, passes = 0, set, frames = globalThis.GPUFRAMES = []
  wrap(GPUAdapter, 'requestDevice', old => async function (d = {}) {
    info.vendor = this.info?.vendor; info.architecture = this.info?.architecture; info.description = this.info?.description
    info.timestamps = this.features.has('timestamp-query')
    if (info.timestamps) d = { ...d, requiredFeatures: [...(d.requiredFeatures ?? []), 'timestamp-query'] }
    device = await old.call(this, d); globalThis.DEVICE = device
    device.addEventListener('uncapturederror', e => (info.errors ??= []).push(e.error.message.slice(0, 200)))
    if (info.timestamps) set = device.createQuerySet({ type: 'timestamp', count: 2 * N })
    return device
  })
  wrap(GPUCommandEncoder, 'beginRenderPass', old => function (d) {
    if (set && passes < N && !d.timestampWrites) { d = { ...d, timestampWrites: { querySet: set, beginningOfPassWriteIndex: 2 * passes, endOfPassWriteIndex: 2 * passes + 1 } }; passes++; this.timed = true }
    return old.call(this, d)
  })
  let pending = null
  wrap(GPUCommandEncoder, 'finish', old => function (d) {
    if (this.timed) {
      const size = 16 * passes, a = device.createBuffer({ size, usage: GPUBufferUsage.QUERY_RESOLVE | GPUBufferUsage.COPY_SRC }), b = device.createBuffer({ size, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ })
      this.resolveQuerySet(set, 0, 2 * passes, a, 0); this.copyBufferToBuffer(a, 0, b, 0, size); pending = { a, b }; passes = 0
    }
    return old.call(this, d)
  })
  // The time spent inside WebGPU calls while the viewer draws, which includes copying data to the browser's GPU process.
  const timed = (type, name) => wrap(type, name, old => function (...a) { const t = performance.now(), r = old.apply(this, a); if (globalThis.T) T.api = (T.api ?? 0) + performance.now() - t; return r })
  timed(GPUDevice, 'createBuffer'); timed(GPUBuffer, 'getMappedRange'); timed(GPUBuffer, 'unmap'); timed(GPUQueue, 'writeBuffer')
  wrap(GPUQueue, 'submit', old => function (list) {
    old.call(this, list)
    if (!pending) return
    const { a, b } = pending; pending = null
    frames.push(b.mapAsync(GPUMapMode.READ).then(() => {
      const t = new BigInt64Array(b.getMappedRange()), v = Array.from(t, Number); b.unmap(); a.destroy(); b.destroy()
      const begin = v.filter((_, k) => k % 2 === 0), end = v.filter((_, k) => k % 2)
      return (Math.max(...end) - Math.min(...begin)) / 1e6
    }, () => null))
  })
}
