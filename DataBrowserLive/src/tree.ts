// The declaration is in Julia: kind :tree, input items, output selection, state expanded, failed and
// scrollTop. This client draws every view of kind :tree with this renderer. The host gives the tree
// as lines, one for each item at one place of the tree, so the renderer holds only the lines on screen.
//
//     ▾ samples              4
//         a                  ●
//         b                  ●
//                  [failed 2 ✕]   ← the failed reads: hidden ✕, alone ✓, or shown; a click moves on
//     ─── Inbox (1,480) ───       ← the source items not read yet, from the address `inbox`
//       c.csv                ○

import './tree.css'
import { around, renderer } from './renderer'
import { whole, type Reply } from './runtime'

const LINE_HEIGHT = 22
const INDENT = 14
const TRIANGLE = '<svg viewBox="0 0 8 8" width="8" height="8"><path d="M2 1l4 3-4 3z" fill="currentColor"/></svg>'

type Line = { id: string; label: string; depth: number; group: boolean; expanded: boolean; count: number; readiness: string }

// The list of ids that a state or an output holds; an output that was never written holds none.
const ids = (reply: Reply): string[] => ((whole(reply) as unknown[] | null) ?? []).map(String)

// Show `line`, at the number `at` of its list, in `div`. Only what changed is set.
const fill = (div: HTMLElement, line: Line, at: number) => {
  div.classList.toggle('group', line.group)
  div.classList.toggle('expanded', line.expanded)
  div.dataset.line = String(at)
  div.style.paddingLeft = `${4 + line.depth * INDENT}px`
  const [twisty, label, count, mark] = Array.from(div.children) as HTMLElement[]
  if (twisty.innerHTML !== (line.group ? TRIANGLE : '')) twisty.innerHTML = line.group ? TRIANGLE : ''
  if (label.textContent !== line.label) label.textContent = line.label
  const counted = line.group ? String(line.count) : ''
  if (count.textContent !== counted) count.textContent = counted
  mark.className = `tree-mark ${line.readiness}`
  mark.title = line.readiness
}

// Show `shown`, the lines from the number `first` on, in `list`, and return their elements. An
// element keeps showing one item at one line number from redraw to redraw, so that a click whose
// press and release land on two redraws stays one click.
const place = (list: HTMLElement, shown: Line[], first: number) => {
  const kept = new Map<string, HTMLElement>()
  for (const div of Array.from(list.children) as HTMLElement[]) kept.set(`${div.dataset.line}/${div.dataset.id}`, div)
  const divs = shown.map((line, i) => {
    const key = `${first + i}/${line.id}`
    let div = kept.get(key)
    kept.delete(key)
    if (!div) {
      div = document.createElement('div')
      div.className = 'tree-line'
      div.dataset.id = line.id
      div.innerHTML = '<span class="tree-twisty"></span><span class="tree-label"></span><span class="tree-count"></span><span class="tree-mark"></span>'
    }
    fill(div, line, first + i)
    return div
  })
  // The elements of the lines that left go first, so that the others stay in the page and only
  // the new ones go in between.
  for (const div of kept.values()) div.remove()
  let next = list.firstElementChild
  for (const div of divs) {
    if (div === next) next = next.nextElementSibling
    else list.insertBefore(div, next)
  }
  return divs
}

const toLine = (row: any): Line => ({
  id: String(row.id),
  label: String(row.label),
  depth: Number(row.depth),
  group: Boolean(row.group),
  expanded: Boolean(row.expanded),
  count: Number(row.count),
  readiness: String(row.readiness),
})

// What the tree does with the failed reads, and the next choice that a click on the badge makes.
const NEXT: Record<string, string> = { hide: 'only', only: 'show', show: 'hide' }
const MARK: Record<string, string> = { hide: '✕', only: '✓', show: '' }

export default renderer('tree', (el, rt, view) => {
  // The spacer has the height of the whole tree, and holds only the visible lines.
  // TODO: a tree of several million lines is taller than a browser allows an element to be.
  const main = document.createElement('div')
  const spacer = document.createElement('div')
  const lines = document.createElement('div')
  main.className = 'tree-main'
  spacer.className = 'tree-spacer'
  lines.className = 'tree-lines'
  spacer.append(lines)
  main.append(spacer)
  // The badge of the failed reads, and the inbox below a separator, which shows while it holds source items.
  const bar = document.createElement('div')
  const badge = document.createElement('button')
  const inbox = document.createElement('div')
  bar.className = 'tree-bar'
  badge.className = 'tree-badge'
  bar.append(badge)
  inbox.className = 'tree-inbox'
  inbox.hidden = true
  inbox.innerHTML = '<div class="tree-separator"></div><div class="tree-inbox-list"><div class="tree-spacer"><div class="tree-lines"></div></div></div>'
  const inboxList = inbox.querySelector<HTMLElement>('.tree-inbox-list')!
  el.classList.add('tree')
  el.append(main, bar, inbox)

  let top = 0 // the scroll position to draw
  let written = 0 // the scroll position last written to the view's state
  let settling = 0 // the timer that writes the scroll position once the scroll stops
  let expanded: string[] = [] // the ids of the expanded groups, as the view's state holds them
  let selected: string[] = [] // the ids of the selected items, as the view's output holds them
  let cursor = -1 // the number of the line that the keyboard moves from
  let anchor = -1 // the number of the line where a range selection starts
  let total = 0 // the number of lines of the whole tree
  let first = 0 // the number of the first line in `shown`
  let shown: Line[] = []
  let typed = '' // the letters typed to jump to a label
  let typing = 0
  let drawing = false
  let again = false

  // Read the lines around the screen and show them. A request made during a read runs once, after it.
  const draw = async () => {
    again = true
    if (drawing) return
    drawing = true
    try {
      while (again) {
        again = false
        // A hidden tree, as behind a zoomed window, keeps its lines until it shows again.
        if (!main.clientHeight) break
        const rows = around(main, top, LINE_HEIGHT)
        const batch = await rt.read(view.inputs.items, { rows })
        if (batch.kind !== 'items') continue
        total = batch.total
        first = rows[0]
        shown = batch.table.toArray().map(toLine)
        const chosen = new Set(selected)
        spacer.style.height = `${total * LINE_HEIGHT}px`
        lines.style.top = `${first * LINE_HEIGHT}px`
        place(lines, shown, first).forEach((div, i) => {
          div.classList.toggle('selected', chosen.has(shown[i].id))
          div.classList.toggle('cursor', first + i === cursor)
        })
        // The element can scroll only now that the spacer has its height.
        if (main.scrollTop !== top) main.scrollTop = top
      }
    } finally {
      drawing = false
    }
  }

  // Expand the group `id`, or collapse it when it is expanded. The host reads the lines after the write.
  const toggle = (id: string) => {
    expanded = expanded.includes(id) ? expanded.filter(x => x !== id) : [...expanded, id]
    rt.write(view.state.expanded, expanded)
    draw()
  }

  // Select the item of `line`: alone, added to or removed from the selection, or with every line from the anchor.
  const select = async (line: number, how: 'one' | 'toggle' | 'range' = 'one') => {
    if (line < 0 || line >= total) return
    const from = how === 'range' && anchor >= 0 ? anchor : line
    // The cursor moves at once, so that the next key starts from it.
    cursor = line
    if (how !== 'range') anchor = line
    const batch = await rt.read(view.inputs.items, { rows: [Math.min(from, line), Math.max(from, line) + 1], columns: ['id'] })
    const found = batch.kind === 'items' ? [...new Set(batch.table.toArray().map(row => String(row.id)))] : []
    if (how !== 'toggle') selected = found
    else selected = selected.includes(found[0]) ? selected.filter(x => x !== found[0]) : [...selected, found[0]]
    rt.write(view.outputs.selection, selected)
    // Keep the line of the cursor on screen.
    top = Math.max(Math.min(top, line * LINE_HEIGHT), (line + 1) * LINE_HEIGHT - main.clientHeight)
    draw()
  }

  // Select the next line whose label starts with the typed letters, from the cursor on and around the end.
  // TODO(scale): the search reads the labels of the tree page by page; search in the host instead.
  const jump = async (letter: string) => {
    clearTimeout(typing)
    typing = window.setTimeout(() => (typed = ''), 700)
    const start = Math.max(cursor, 0) + (typed ? 0 : 1)
    typed += letter.toLowerCase()
    for (let searched = 0; searched < total; ) {
      const at = (start + searched) % total
      const end = Math.min(at + 1000, total)
      const batch = await rt.read(view.inputs.items, { rows: [at, end], columns: ['label'] })
      const found = batch.kind !== 'items' ? -1 : batch.table.toArray().findIndex(row => String(row.label).toLowerCase().startsWith(typed))
      if (found >= 0) return select(at + found)
      searched += end - at
    }
  }

  // A scroll reads more lines only when the lines drawn no longer cover the screen and a screen around it.
  main.onscroll = () => {
    top = main.scrollTop
    // The view's state gets the scroll position once the scroll stops: a write at each scroll
    // event would reach the host 60 times a second, and delay its answers to the reads.
    clearTimeout(settling)
    settling = window.setTimeout(() => top !== written && rt.write(view.state.scrollTop, (written = top)), 300)
    const drawn: [number, number] = [first, first + shown.length]
    if (around(main, top, LINE_HEIGHT, drawn, total) !== drawn) draw()
  }

  // The badge shows the number of failed reads and what the tree does with them.
  let failed = 'hide'
  let failures = 0
  const drawBadge = () => {
    badge.textContent = `failed ${failures.toLocaleString('en-US')} ${MARK[failed] ?? ''}`.trimEnd()
    badge.title = failed === 'hide' ? 'Hidden' : failed === 'only' ? 'Only' : 'Shown'
    badge.classList.toggle('on', failed !== 'hide')
  }
  badge.onclick = () => {
    failed = NEXT[failed] ?? 'hide'
    rt.write(view.state.failed, failed)
    drawBadge()
    draw()
  }
  rt.subscribe(view.state.failed, async () => {
    failed = String(whole(await rt.read(view.state.failed)) ?? 'hide')
    drawBadge()
    draw()
  })
  rt.subscribe('failed', async () => {
    const batch = await rt.read('failed', { rows: [0, 0] })
    failures = batch.kind === 'items' ? batch.total : 0
    drawBadge()
  })

  // The inbox: the lines on screen of the address `inbox`. It closes while it holds no source item.
  // TODO: select a source item of the inbox, which reads it first.
  const inboxLines = inbox.querySelector<HTMLElement>('.tree-lines')!
  const inboxSpacer = inbox.querySelector<HTMLElement>('.tree-spacer')!
  const drawInbox = async () => {
    if (!inbox.hidden && !inboxList.clientHeight) return
    const rows = around(inboxList, inboxList.scrollTop, LINE_HEIGHT)
    const batch = await rt.read('inbox', { rows })
    if (batch.kind !== 'items') return
    inbox.hidden = batch.total === 0
    inbox.querySelector('.tree-separator')!.textContent = `Inbox (${batch.total.toLocaleString('en-US')})`
    inboxSpacer.style.height = `${batch.total * LINE_HEIGHT}px`
    inboxLines.style.top = `${rows[0] * LINE_HEIGHT}px`
    place(inboxLines, batch.table.toArray().map(toLine), rows[0])
  }
  inboxList.onscroll = drawInbox
  // The inbox draws again once it has its height: when it opens, and when the tree shows again.
  new ResizeObserver(drawInbox).observe(inboxList)
  rt.subscribe('inbox', drawInbox)
  lines.onclick = event => {
    const target = event.target as HTMLElement
    const line = target.closest<HTMLElement>('.tree-line')
    if (!line) return
    if (target.closest('.tree-twisty') && line.classList.contains('group')) return toggle(line.dataset.id!)
    select(Number(line.dataset.line), event.shiftKey ? 'range' : event.metaKey || event.ctrlKey ? 'toggle' : 'one')
  }
  // The window has the keyboard focus, so the keys arrive there.
  const parent = el.parentElement
  const keys = (event: KeyboardEvent) => {
    if (!el.isConnected) return parent?.removeEventListener('keydown', keys)
    if (event.altKey || event.metaKey || event.ctrlKey) return
    const line = shown[cursor - first]
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      select(Math.min(Math.max(cursor + (event.key === 'ArrowDown' ? 1 : -1), 0), total - 1), event.shiftKey ? 'range' : 'one')
    } else if (event.key === 'ArrowRight' && line) {
      // Expand a collapsed group, and move into an expanded one.
      line.group && !line.expanded ? toggle(line.id) : select(cursor + 1)
    } else if (event.key === 'ArrowLeft' && line) {
      // Collapse an expanded group, and move from any other line to the group above it.
      let above = cursor - first - 1
      while (above >= 0 && shown[above].depth >= line.depth) above--
      if (line.expanded) toggle(line.id)
      else if (above >= 0) select(first + above)
    } else if (event.key.length === 1 && (event.key !== ' ' || typed)) {
      jump(event.key)
    } else return
    event.preventDefault()
  }
  parent?.addEventListener('keydown', keys)
  new ResizeObserver(draw).observe(main)

  // The expanded groups and the selection can also change in the host or in another window.
  rt.subscribe(view.state.expanded, async () => {
    expanded = ids(await rt.read(view.state.expanded))
    draw()
  })
  rt.subscribe(view.outputs.selection, async () => {
    selected = ids(await rt.read(view.outputs.selection))
    draw()
  })
  // Start from the scroll position kept in the view's state, when the host has one.
  // TODO: two windows of one view should each keep their own scroll position.
  rt.read(view.state.scrollTop)
    .then(batch => (top = written = Number(whole(batch) ?? 0)))
    .catch(() => {})
    .finally(() => rt.subscribe(view.inputs.items, draw))
})
