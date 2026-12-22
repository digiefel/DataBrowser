// The status window: what the workspace does now, its work by type of value, its last two minutes,
// the host, the limit of its cache, and the errors. It opens above the status bar and reads the
// addresses `status`, `config`, `types`, `timeline` and `errors` while it is open. Every read takes the time of the number of types, of the
// seconds shown and of the errors on screen.

import { whole, type Runtime } from './runtime'
import { around } from './renderer'
import { fuzzy } from './picker'

// Every error line is 22px high, as in style.css.
const LINE_HEIGHT = 22
// Rates count the items of the last 5 seconds.
const RATE_WINDOW = 5000
// The seconds of the timeline that the window shows.
const TIMELINE_SECONDS = 120

/** One error of the workspace, as a row of the address `errors`. */
type Failure = { index: number; id: string; call: string; summary: string; at?: number[] }

const html = (text: unknown) => String(text).replace(/[&<>"]/g, c => `&#${c.charCodeAt(0)};`)
const count = (n: number) => n.toLocaleString('en-US')
const bytes = (n: number) => (n >= 2 ** 30 ? `${(n / 2 ** 30).toFixed(1)} GB` : `${Math.round(n / 2 ** 20)} MB`)
const duration = (s: number) => (s >= 1 ? `${s.toFixed(1)} s` : s >= 1e-3 ? `${(s * 1e3).toFixed(1)} ms` : `${Math.round(s * 1e6)} µs`)

/**
 * Show the status window, or move to its errors when `errors` is true. A second call closes it.
 * `selectItem` selects the item of an error.
 */
export function toggleStatus(rt: Runtime, selectItem: (id: string) => void, errors = false) {
  const open = document.querySelector<HTMLElement>('db-status')
  if (open && !errors) return open.dispatchEvent(new Event('close'))
  if (open) return open.querySelector('.status-errors')!.scrollIntoView({ block: 'nearest' })

  const before = document.activeElement as HTMLElement | null
  const panel = document.createElement('db-status')
  panel.tabIndex = -1
  panel.innerHTML = `
    <header>Status<button class="close" title="Close · Escape">×</button></header>
    <div class="status-body">
      <p class="status-failure failed" hidden></p>
      <section class="status-activity"></section>
      <h3>By type</h3>
      <table class="status-types"><thead><tr><th>Type</th><th>Read</th><th>Processed</th><th>Failed</th><th>Time/item</th></tr></thead><tbody></tbody></table>
      <h3>Last 2 minutes</h3>
      <div class="status-timeline"></div>
      <h3>Host</h3>
      <div class="status-host"></div>
      <label class="status-cache">cache <span></span> of <input class="cache-limit" size="7" spellcheck="false" title="cache_memory_limit"></label>
      <section class="status-errors">
        <h3>Errors <span class="count"></span></h3>
        <input placeholder="Filter" spellcheck="false">
        <div class="status-list"><div class="status-spacer"><div class="status-lines"></div></div></div>
        <pre class="status-message" hidden></pre>
      </section>
    </div>`
  document.body.append(panel)
  const $ = <T extends HTMLElement>(selector: string) => panel.querySelector<T>(selector)!
  const list = $('.status-list'), spacer = $('.status-spacer'), lines = $('.status-lines')
  const input = $<HTMLInputElement>('.status-errors input'), message = $('.status-message')

  // The samples of the counts in the last seconds, from which the rates follow.
  const samples: { time: number; read: number; completed: number }[] = []
  const rate = (key: 'read' | 'completed') => {
    const first = samples[0], last = samples[samples.length - 1]
    const seconds = (last.time - first.time) / 1000
    return seconds >= 1 ? `${count(Math.round((last[key] - first[key]) / seconds))}/s` : ''
  }
  const line = (word: string, done: number, all: number, speed = '') =>
    `<span>${word}</span><span class="numbers">${count(done)}${all ? ` / ${count(all)}` : ''}</span>` +
    (all ? `<progress max="${all}" value="${done}"></progress>` : '<span></span>') + `<span class="rate">${speed}</span>`

  let status: any = {}
  const drawStatus = async () => {
    const text = await rt.read('status').then(whole, () => null)
    if (typeof text !== 'string') return
    status = JSON.parse(text)
    const now = performance.now()
    samples.push({ time: now, read: status.read, completed: status.completed })
    while (samples.length > 2 && samples[1].time < now - RATE_WINDOW) samples.shift()
    // Why a source, `tags.txt` or the engine failed, which the list of errors does not show.
    const failure = $('.status-failure')
    failure.hidden = status.level !== 'error' || status.label === 'Errors'
    failure.textContent = status.detail
    $('.status-activity').innerHTML =
      line('Finding', status.sources, 0, status.finding ? 'found' : 'done') +
      line('Reading', status.read, status.sources, status.read < status.sources ? rate('read') : '') +
      line('Processing', status.completed, status.total, status.completed < status.total ? rate('completed') : '')
    $('.status-host').textContent =
      `workers ${status.working}/${status.workers} busy · heap ${bytes(status.heap)}`
    $('.status-cache span').textContent = bytes(status.cache)
  }

  // The setting `cache_memory_limit` of the project config: a size such as "1 GB", written when the person leaves the field
  // or presses Enter. When the host refuses the text, the field is marked and shows why; Escape gives back the setting.
  const limit = $<HTMLInputElement>('.cache-limit')
  let saved = ''
  const drawLimit = async () => {
    const config = await rt.read('config').then(whole, () => null)
    if (typeof config !== 'string') return
    saved = JSON.parse(config).cache_memory_limit
    if (document.activeElement !== limit) limit.value = saved
  }
  const refused = (message: string | undefined) => {
    limit.classList.toggle('invalid', message !== undefined)
    limit.title = message ?? 'cache_memory_limit'
  }
  limit.oninput = () => refused(undefined)
  limit.onchange = async () => refused(await rt.write('config', { cache_memory_limit: limit.value.trim() }))
  limit.onkeydown = event => {
    event.stopPropagation()
    if (event.key === 'Escape') {
      limit.value = saved
      refused(undefined)
    }
    if (event.key === 'Escape' || event.key === 'Enter') panel.focus()
  }

  const drawTypes = async () => {
    const reply = await rt.read('types').catch(() => null)
    if (reply?.kind !== 'table') return
    $('.status-types tbody').innerHTML = reply.table.toArray().map(row => {
      const fraction = (done: number, all: number) => (all ? `${count(done)} / ${count(all)}` : '')
      return `<tr><td title="${html(row.type)}">${html(row.type)}</td><td>${fraction(row.read, row.reads)}</td>` +
        `<td>${fraction(row.processed, row.processes)}</td><td class="${row.failed ? 'failed' : ''}">${row.failed ? count(row.failed) : ''}</td>` +
        `<td>${row.jobs ? duration(row.seconds / Number(row.jobs)) : ''}</td></tr>`
    }).join('')
  }

  // One line for each measure of the timeline, a second for each point; the scale of a line goes
  // from 0 to its largest value on screen, or to `top`. Pauses mark the seconds in which work
  // remained and the items were not published for half a second.
  const drawTimeline = async () => {
    const columns = ['reads', 'processes', 'workers', 'bookkeeper', 'gc', 'queued', 'gap', 'given']
    const reply = await rt.read('timeline', { columns }).catch(() => null)
    if (reply?.kind !== 'table') return
    const column = (name: string) => Array.from(reply.table.getChild(name)?.toArray() ?? [], Number).slice(-TIMELINE_SECONDS)
    const gap = column('gap'), given = column('given'), queued = column('queued')
    const paused = gap.map((g, i): number => (g >= 0.5 && given[i] + queued[i] > 0 ? 1 : 0))
    const percent = (x: number) => `${Math.round(100 * x)}%`
    const measures: [string, number[], (x: number) => string, number?][] = [
      ['Reads', column('reads'), x => `${count(x)}/s`],
      ['Processes', column('processes'), x => `${count(x)}/s`],
      ['Workers', column('workers'), x => `${x.toFixed(1)} busy`, status.workers],
      ['Bookkeeper', column('bookkeeper'), percent, 1],
      ['GC', column('gc'), percent, 1],
      ['Queued', queued, count],
    ]
    const points = (values: number[], top: number) => values.map((v, i) => `${i},${(1 - v / top).toFixed(3)}`).join(' ')
    const spark = (values: number[], top: number) =>
      `<svg viewBox="0 0 ${TIMELINE_SECONDS - 1} 1" preserveAspectRatio="none"><polyline points="${points(values, top)}"/></svg>`
    $('.status-timeline').innerHTML = measures.map(([word, values, format, top]) =>
      `<span>${word}</span>${spark(values, top ?? Math.max(1, ...values))}<span class="rate">${values.length ? format(values[values.length - 1]) : ''}</span>`
    ).join('') + `<span>Pauses</span><svg viewBox="0 0 ${TIMELINE_SECONDS - 1} 1" preserveAspectRatio="none">` +
      paused.map((p, i) => (p ? `<line class="pause" x1="${i}" x2="${i}" y1="0" y2="1"/>` : '')).join('') +
      `</svg><span class="rate">${count(paused.reduce((a, b) => a + b, 0))}</span>`
  }

  // The error lines: with no filter, the lines on screen are read by their place in `errors`;
  // with a filter, the ids and summaries of every error are read once for each revision.
  // TODO(scale): filter the errors in the host, so that a filter reads only the lines on screen.
  let total = 0
  let matches: Failure[] | undefined
  let everything: Failure[] | undefined
  let shown: Failure[] = []
  let first = 0
  let cursor = 0
  let expanded = -1
  const length = () => matches?.length ?? total
  const drawErrors = async () => {
    const [from, to] = around(list, list.scrollTop, LINE_HEIGHT, undefined, length())
    const end = Math.min(to, length())
    let rows: Failure[]
    if (matches) rows = matches.slice(from, end)
    else {
      const reply = await rt.read('errors', { range: [from, end], columns: ['id', 'call', 'summary'] }).catch(() => null)
      if (reply?.kind !== 'table') return
      total = reply.total
      rows = reply.table.toArray().map((row, i) => ({ index: from + i, id: String(row.id), call: String(row.call), summary: String(row.summary) }))
    }
    first = from
    shown = rows
    $('.status-errors .count').textContent = total ? count(total) : ''
    spacer.style.height = `${length() * LINE_HEIGHT}px`
    lines.style.top = `${from * LINE_HEIGHT}px`
    lines.innerHTML = rows.map((row, i) => {
      // The letters that match the filter are bold, as in the picker.
      const id = [...row.id].map((letter, k) => (row.at?.includes(k) ? `<b>${html(letter)}</b>` : html(letter))).join('')
      return `<div class="status-line${first + i === cursor ? ' cursor' : ''}${row.index === expanded ? ' expanded' : ''}" data-line="${first + i}">` +
        `<span class="twisty">▸</span><span class="id">${id}</span><span class="call">${row.call}</span><span class="summary">${html(row.summary)}</span></div>`
    }).join('')
  }
  const filter = async () => {
    if (!input.value) matches = undefined
    else {
      if (!everything) {
        const reply = await rt.read('errors', { columns: ['id', 'call', 'summary'] }).catch(() => null)
        if (reply?.kind !== 'table') return
        everything = reply.table.toArray().map((row, index) => ({ index, id: String(row.id), call: String(row.call), summary: String(row.summary) }))
      }
      matches = everything
        .map(row => ({ row, match: fuzzy(input.value, `${row.id} ${row.summary}`) }))
        .filter(entry => entry.match)
        .sort((a, b) => b.match!.score - a.match!.score)
        .map(({ row, match }) => ({ ...row, at: match!.at }))
    }
    cursor = 0
    list.scrollTop = 0
    drawErrors()
  }

  // Select the item of the error on the line `at`, and show the line.
  const select = (at: number, expand?: boolean) => {
    cursor = Math.min(Math.max(at, 0), length() - 1)
    list.scrollTop = Math.min(list.scrollTop, cursor * LINE_HEIGHT)
    list.scrollTop = Math.max(list.scrollTop, (cursor + 1) * LINE_HEIGHT - list.clientHeight)
    const row = shown[cursor - first]
    if (row && expand !== undefined) {
      expanded = expand ? row.index : -1
      message.hidden = !expand
      if (expand) rt.read('errors', { range: [row.index, row.index + 1], columns: ['message'] })
        .then(reply => (message.textContent = reply.kind === 'table' ? String(reply.table.get(0)?.message ?? '') : ''))
    }
    if (row) selectItem(row.id)
    drawErrors()
  }
  lines.onclick = event => {
    const target = event.target as HTMLElement
    const at = Number(target.closest<HTMLElement>('.status-line')?.dataset.line)
    if (Number.isNaN(at)) return
    const row = shown[at - first]
    select(at, target.closest('.twisty') ? row?.index !== expanded : undefined)
  }
  list.onscroll = () => drawErrors()
  input.oninput = filter

  const keys = (event: KeyboardEvent) => {
    if (event.key === 'Escape') close()
    else if (event.key === 'ArrowDown' || event.key === 'ArrowUp') select(cursor + (event.key === 'ArrowDown' ? 1 : -1))
    else if (event.key === 'Enter') select(cursor)
    else if (event.key === 'ArrowRight' && event.target !== input) select(cursor, true)
    else if (event.key === 'ArrowLeft' && event.target !== input) select(cursor, false)
    else return
    event.preventDefault()
    event.stopPropagation()
  }
  panel.addEventListener('keydown', keys)

  // Follow the five addresses while the window is open; a timer keeps the rates current.
  const stops = [
    rt.subscribe('status', drawStatus),
    rt.subscribe('config', drawLimit),
    rt.subscribe('types', drawTypes),
    rt.subscribe('timeline', drawTimeline),
    rt.subscribe('errors', () => {
      everything = undefined
      return input.value ? filter() : drawErrors()
    }),
  ]
  const timer = window.setInterval(drawStatus, 1000)
  const close = () => {
    stops.forEach(stop => stop())
    clearInterval(timer)
    panel.remove()
    before?.focus()
  }
  panel.addEventListener('close', close)
  $('.close').onclick = close
  if (errors) requestAnimationFrame(() => $('.status-errors').scrollIntoView({ block: 'nearest' }))
  ;(errors ? input : panel).focus()
}
