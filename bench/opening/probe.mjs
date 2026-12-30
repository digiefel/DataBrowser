// How long the interface waits while a project opens. It starts `host.jl` in a new Julia process, and
// acts as DataBrowserLive with the status window open; `analyze.jl` then says what the interactive
// thread of the host did in each wait. It is JavaScript, as the web client is, so that nothing
// compiles on this side.
//     node probe.mjs <items or script> <threads> <seconds> <out folder> [again]
// A connection of its own reads `status` every 50 ms: the time of that read is what the smallest
// action of a user waits. With `again`, a generated project keeps the catalog of the last run.
// `PROBE_FLAGS` gives Julia more flags, such as `--trace-compile=<file> --trace-compile-timing`,
// `PROBE_PROJECT` gives another environment for the host, `PROBE_PROFILE=0` turns its samples off, and
// `PROBE_ALLOCS=0.0002` records that share of the allocations in place of the samples, and
// `PROBE_WINDOWS=0` leaves out the windows, so that only `status` is read.
import { spawn, execFileSync } from 'node:child_process'
import { createRequire } from 'node:module'
import { createInterface } from 'node:readline'
import * as fs from 'node:fs'
import * as path from 'node:path'
const here = import.meta.dirname, repo = path.resolve(here, '../..')
const require = createRequire(path.join(repo, 'lib/DataBrowserLive/web/package.json'))
const { encode, decode } = require('@msgpack/msgpack')
const { tableFromIPC } = require('apache-arrow')

const [what, threads, seconds, folder, ...more] = process.argv.slice(2)
const out = path.resolve(folder), real = fs.existsSync(what)
fs.mkdirSync(out, { recursive: true })
const script = real ? path.resolve(what) : path.join(repo, 'bench/session/project.jl')
const project = real ? path.dirname(script) : path.join(out, 'project')
if (!real) {
  if (!more.includes('again')) fs.rmSync(project, { recursive: true, force: true })
  fs.mkdirSync(project, { recursive: true })
  fs.copyFileSync(path.join(repo, 'bench/session/smooth.jl'), path.join(project, 'smooth.jl'))
  fs.writeFileSync(path.join(project, 'Project.toml'), '')
}
const library = path.join(out, process.platform === 'darwin' ? 'libclock.dylib' : 'libclock.so')
execFileSync('cc', ['-O2', '-shared', '-fPIC', '-o', library, path.join(here, 'clock.c')])

const now = () => (performance.timeOrigin + performance.now()) / 1000
const sleep = ms => new Promise(done => setTimeout(done, ms))
const events = {}, waiting = {}
const launched = now()
const environment = process.env.PROBE_PROJECT ?? (real ? project : path.join(repo, 'bench'))
const host = spawn('julia', ['--startup-file=no', `--project=${environment}`, `--threads=${threads}`, ...(process.env.PROBE_FLAGS?.split(' ') ?? []), path.join(here, 'host.jl'), script, project, path.join(out, 'host.json'), library, seconds],
  { cwd: project, stdio: ['pipe', 'pipe', fs.openSync(path.join(out, 'host.log'), 'w')],
    env: { ...process.env, SESSION_ITEMS: real ? '0' : what, SESSION_FOLDER: project, ...(real ? { SESSION_REAL: '1' } : {}) } })
const ended = new Promise(done => host.on('exit', done))
ended.then(code => { if (!events.closed) { console.error(`The host ended (${code}): see ${out}/host.log`); process.exit(1) } })
createInterface({ input: host.stdout }).on('line', line => {
  const found = /^@ (\S+) (\S+) (.*)$/.exec(line)
  if (!found) return
  events[found[2]] = [Number(found[1]), JSON.parse(found[3])]
  waiting[found[2]]?.()
})
const event = name => events[name] ? Promise.resolve(events[name]) : new Promise(done => (waiting[name] = () => done(events[name])))

// A connection, with the messages of `runtime.ts`.
function connect(url) {
  const socket = new WebSocket(url), open = new Map(), parts = new Map()
  socket.binaryType = 'arraybuffer'
  let count = 0
  socket.onmessage = ({ data }) => {
    const id = new DataView(data).getUint32(0, true), arrived = parts.get(id) ?? []
    arrived.push(Buffer.from(data, 5))
    if (!new Uint8Array(data)[4]) return void parts.set(id, arrived)
    parts.delete(id)
    open.get(id)?.(decode(Buffer.concat(arrived)))
  }
  const start = (message, answer) => {
    const id = ++count
    open.set(id, reply => answer(reply, () => open.delete(id)))
    socket.send(encode({ ...message, id }, { ignoreUndefined: true }))
  }
  const ask = message => new Promise((done, fail) => start(message, (reply, forget) => {
    forget()
    reply.op === 'error' ? fail(new Error(reply.message)) : done(reply)
  }))
  return {
    ready: new Promise(done => (socket.onopen = done)),
    subscribe: (address, f) => start({ op: 'subscribe', address }, reply => f(reply.revision)),
    read: (address, part = {}) => ask({ op: 'read', address, part }),
    write: (address, value) => ask({ op: 'write', address, value }),
  }
}

const url = (await event('served'))[1].address, start = (await event('project'))[0]
// Every wait: the time it started, its seconds, and what waited.
const waits = [], errors = {}
let stop = false
const note = async (name, f) => {
  const s = now()
  try { return await f() } catch (error) { errors[name] = String(error).slice(0, 200) } finally { waits.push([s, now() - s, name]) }
}
const probe = connect(url), client = connect(url)
await Promise.all([probe.ready, client.ready])
;(async () => { while (!stop) { const s = now(); await note('status', () => probe.read('status')); await sleep(Math.max(1, 50 - 1000 * (now() - s))) } })()
// How late a timer of this process fires: its own share of each wait.
let late = 0, last = performance.now()
setInterval(() => { const t = performance.now(); late = Math.max(late, t - last - 10); last = t }, 10).unref()

// A window reads its address at each new revision, one read at a time, as `subscribe` of `runtime.ts`.
const revisions = {}
const follow = (address, f) => {
  let running = false, next
  client.subscribe(address, async revision => {
    revisions[address] = revision
    next = revision
    if (running || !f) return
    running = true
    while (next !== undefined && !stop) { next = undefined; await note(`window ${address}`, f) }
    running = false
  })
}
let shown = []
if (process.env.PROBE_WINDOWS !== '0') {
  follow('views', () => client.read('views'))
  follow('views/tree/output', async () => {
    const reply = await client.read('views/tree/output', { range: [0, 60] })
    shown = tableFromIPC(reply.output.items).toArray().map(row => String(row.id))
  })
  follow('inbox', () => client.read('inbox', { range: [0, 24] }))
  follow('failed', () => client.read('failed', { range: [0, 24] }))
  follow('views/metadata/output', () => client.read('views/metadata/output', { range: [0, 40] }))
  follow('status', () => client.read('status'))
  follow('types', () => client.read('types'))
  follow('timeline', () => client.read('timeline', { columns: ['reads', 'processes', 'workers', 'bookkeeper', 'gc', 'queued', 'gap', 'given'] }))
  follow('errors', () => client.read('errors', { range: [0, 30], columns: ['id', 'call', 'summary'] }))
  follow('views/data/output')
  // A user who clicks an item of the tree each second: until the tree knows the selection, and
  // until the data of the item is there.
  ;(async () => {
    for (let n = 0; !stop; ) {
      await sleep(1000)
      if (!shown.length) continue
      const x = shown[(n += 7) % shown.length]
      await note('click', async () => { await client.write('views/tree/output/selection', [x]); await client.read('views/tree/output/selection') })
      await note('data of the clicked item', async () => {
        while (!stop) {
          const before = revisions['views/data/output']
          const reply = await client.read(`views/data/output/${encodeURIComponent(x)}`, { rows: [0, 40] })
          if (!reply.working) return
          while (revisions['views/data/output'] === before && !stop) await sleep(5)
        }
      })
    }
  })()
}
const counts = []
for (let quiet = 0; now() - start < Number(seconds) && quiet < 10; ) {
  const s = JSON.parse((await client.read('status')).text)
  counts.push([now() - start, s.sources, s.read, s.completed, s.total])
  quiet = !s.busy && s.sources > 0 && s.completed === s.total ? quiet + 1 : 0
  await sleep(200)
}
const idle = now() - start
stop = true
await sleep(300)
host.stdin.write('save\n')
await event('saved')
host.stdin.write('close\n')
fs.writeFileSync(path.join(out, 'client.json'), JSON.stringify({ launched, start, idle, waits, counts, events, late, errors }))
await ended
console.log(`This client was late by ${late.toFixed(0)} ms at most.`, errors)
process.exit(0)
