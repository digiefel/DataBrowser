// The declaration is in Julia: `TreeView`. This client draws every view of kind :tree with this renderer. The host gives the tree
// as lines, one for each item at one place of the tree, so the renderer holds only the lines on
// screen. The host also sorts and filters the tree, by the states that the header writes.
//
//     [Filter   ] [Group by: wafer] [Sort: label]      ← the states search, groupby and sort
//     (check ✕) (2 ≤ pulse ≤ 5 ✓) + Filter    ← the other parts of the state filter: shown, hidden ✕ or alone ✓
//     ▾ samples              4
//         a                  ●
//         b                  ●
//                  [failed 2 ✕]   ← the failed reads: hidden ✕, alone ✓, or shown; a click moves on
//     ─── Inbox (1,480) ───       ← the source items not read yet, from the address `inbox`
//       c.csv                ○

import { html, render } from 'lit-html'
import type { Table } from 'apache-arrow'
import './tree.css'
import { howOf, scrolledList } from './list'
import { around, renderer } from './renderer'
import { pick } from './picker'
import { read as readFilter, write as writeFilter, type Condition, type Key } from './filter'
import { output } from './runtime'
import { LINE_HEIGHT } from './phone'

const INDENT = 14
const TRIANGLE = '<svg viewBox="0 0 8 8" width="8" height="8"><path d="M2 1l4 3-4 3z" fill="currentColor"/></svg>'

type Line = {
  id: string
  label: string
  depth: number
  group: boolean
  expanded: boolean
  count: number
  readiness: string
  color: string
}

// Show `line`, at the number `at` of its list, in `div`. Only what changed is set.
const fill = (div: HTMLElement, line: Line, at: number) => {
  div.classList.toggle('group', line.group)
  div.classList.toggle('expanded', line.expanded)
  div.dataset.line = String(at)
  div.style.paddingLeft = `${4 + line.depth * INDENT}px`
  const [twisty, label, count, mark] = Array.from(div.children) as HTMLElement[]
  if (twisty.innerHTML !== (line.group ? TRIANGLE : '')) twisty.innerHTML = line.group ? TRIANGLE : ''
  if (label.textContent !== line.label) label.textContent = line.label
  label.style.color = line.color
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
  color: String(row.color ?? ''),
})

// The ids of the items of `table`, each once.
const idsOf = (table: Table): string[] => [...new Set(table.toArray().map(row => String(row.id)))]

// What the tree does with the failed reads, and the next choice that a click on the badge makes.
const NEXT: Record<string, string> = { hide: 'only', only: 'show', show: 'hide' }
const MARK: Record<string, string> = { hide: '✕', only: '✓', show: '' }
// A click on a tag or a condition moves it from shown to hidden, to shown alone, and back.
const STEP: Record<string, string> = { show: 'hide', hide: 'only', only: 'show' }

// The text of the button of a condition, as `2 ≤ pulse ≤ 5`.
const conditionText = (c: Condition) => {
  if (c.sql !== undefined) return c.sql
  const from = c.from.trim()
  const to = c.to.trim()
  const range = from && to ? `${from} ≤ ${c.key} ≤ ${to}` : from ? `${c.key} ≥ ${from}` : to ? `${c.key} ≤ ${to}` : c.key
  return c.text ? `${range} contains ${c.text}` : range
}

// Open a menu at the place `x`, `y` of the page with the elements `content`. It closes on a click
// outside it and on Escape, and the returned function closes it too.
const menu = (x: number, y: number, content: HTMLElement[]) => {
  const panel = document.createElement('div')
  panel.className = 'tree-menu'
  panel.append(...content)
  panel.style.left = `${Math.min(x, window.innerWidth - 220)}px`
  panel.style.top = `${y}px`
  const close = () => {
    panel.remove()
    document.removeEventListener('pointerdown', outside, true)
    document.removeEventListener('keydown', escape, true)
  }
  // The picker opens above the menu, so a click in the picker keeps the menu.
  const outside = (event: Event) => panel.contains(event.target as Node) || document.querySelector('db-picker') || close()
  const escape = (event: KeyboardEvent) => event.key === 'Escape' && !document.querySelector('db-picker') && close()
  document.addEventListener('pointerdown', outside, true)
  document.addEventListener('keydown', escape, true)
  document.body.append(panel)
  return close
}

// A button with the text `text` that calls `f`.
const button = (text: string, f: (event: MouseEvent) => void, className = 'button') => {
  const b = document.createElement('button')
  b.className = className
  b.textContent = text
  b.onclick = f
  return b
}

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
  // The toolbars: the text filter, the Group by and Sort buttons, then the tags and the conditions. `drawHeader` draws them.
  const header = document.createElement('div')
  const empty = document.createElement('div')
  header.className = 'tree-header'
  empty.className = 'tree-empty'
  empty.textContent = 'No matches'
  empty.hidden = true
  el.classList.add('tree')
  el.append(header, empty, main, bar, inbox)

  // The states of the view that the tree follows: the ids of the expanded groups, and of the groups
  // collapsed while the filters open them; the order, as the text of a SQL ORDER BY, such as
  // "pulse DESC, label"; the kinds of groups checked or unchecked; the filter, as a SQL condition; and
  // what to do with the failed reads.
  const state = view.state as { expanded?: string[]; collapsed?: string[]; sort?: string; groupby?: Record<string, boolean>; filter?: string; search?: string; failed?: string }
  let kinds: { kind: string; label: string; groupby: boolean }[] = [] // the kinds of the groups of the workspace
  let filter = '' // the state filter that `tags` and `conditions` show
  let tags: Record<string, string> = {} // the tags in the filter, each with "hide" or "only"
  let conditions: Condition[] = [] // the other conditions in the filter, and those turned off, which only this window keeps
  let known: { name: string; color: string }[] = [] // the tags of the workspace
  let keys: Key[] = [] // the metadata keys of the workspace
  let first = 0 // the number of the first line in `shown`
  let shown: Line[] = []
  let typed = '' // the letters typed to jump to a label
  let typing = 0

  // The list scrolls the lines and selects them. Besides Up and Down, the keys of the tree are in `keydown` below.
  const list = scrolledList({
    el,
    scroller: main,
    spacer,
    rt,
    view,
    height: LINE_HEIGHT,
    show: async (rows, chosen, cursor) => {
      // The host refuses an order or a filter that is no SQL, and the tree shows why in place of its lines.
      let refused = ''
      const found = await output(rt, view.output, { range: rows }).catch(error => ((refused = String(error.message)), { total: 0 }))
      if (!found) return undefined
      first = rows[0]
      shown = found.items?.toArray().map(toLine) ?? []
      empty.textContent = refused || 'No matches'
      empty.hidden = found.total > 0 || !(refused || filter || state.search?.trim())
      lines.style.top = `${first * LINE_HEIGHT}px`
      place(lines, shown, first).forEach((div, i) => {
        div.classList.toggle('selected', chosen.has(shown[i].id))
        div.classList.toggle('cursor', first + i === cursor)
      })
      return { total: found.total, count: shown.length }
    },
    ids: async rows => {
      const range = await output(rt, view.output, { range: rows, columns: ['id'] })
      return range ? idsOf(range.items) : []
    },
    keydown: event => keydown(event),
  })
  const draw = list.draw

  // Expand the group of `line`, or collapse it when it is open. A group that the filters open
  // collapses into the state `collapsed`. The host reads the lines after the write.
  const toggle = (line: Line) => {
    const id = line.id
    const [expanded, collapsed] = [state.expanded ?? [], state.collapsed ?? []]
    view.write({
      expanded: line.expanded ? expanded.filter(x => x !== id) : [...expanded, id],
      collapsed: line.expanded ? [...collapsed, id] : collapsed.filter(x => x !== id),
    })
  }

  // What a new filter also writes: the groups collapsed under the earlier filters open again.
  const filtered = () => (state.collapsed?.length ? { collapsed: [] } : {})
  // Write the tags and the conditions to the view's state.
  const writeFilters = () => {
    filter = writeFilter({ tags, conditions }, keys)
    view.write({ filter, ...filtered() })
    drawHeader()
  }
  // The words of the text field reach the state search once the typing pauses.
  let pausing = 0
  const search = (event: Event) => {
    const { value } = event.target as HTMLInputElement
    clearTimeout(pausing)
    pausing = window.setTimeout(() => view.write({ search: value, ...filtered() }), 150)
  }

  // The Sort button shows the state sort. Its menu holds the text of the SQL ORDER BY, which Enter
  // writes, such as "pulse DESC, label"; the columns are id, label and the metadata keys.
  let closeSort = () => {}
  const openSort = (event: Event) => {
    const rect = (event.currentTarget as HTMLElement).getBoundingClientRect()
    closeSort()
    const text = Object.assign(document.createElement('input'), { className: 'field', value: state.sort ?? '', spellcheck: false })
    text.placeholder = 'ORDER BY, such as: pulse DESC, label'
    text.title = `Columns: id, label${keys.map(k => `, "${k.key}"`).join('')}`
    text.onkeydown = event => {
      if (event.key !== 'Enter') return
      view.write({ sort: text.value.trim() })
      closeSort()
    }
    closeSort = menu(rect.left, rect.bottom + 2, [text])
    text.focus()
  }

  // The Group by button names the kinds of groups that the tree groups by. Its menu has a line for
  // each kind of the groups of the workspace, with a checkmark when the tree groups by it: as the
  // state groupby says, or else as the project says.
  const grouped = (k: { kind: string; groupby: boolean }) => state.groupby?.[k.kind] ?? k.groupby
  let closeGroup = () => {}
  const openGroup = (rect: DOMRect) => {
    closeGroup()
    const rows = kinds.map(k =>
      button(`${grouped(k) ? '✓' : '\u2003'} ${k.label}`, () => {
        view.write({ groupby: { ...state.groupby, [k.kind]: !grouped(k) } })
        openGroup(rect)
      }),
    )
    const none = Object.assign(document.createElement('div'), { className: 'tree-menu-word', textContent: 'No groups' })
    closeGroup = menu(rect.left, rect.bottom + 2, rows.length ? rows : [none])
  }

  // The filter bar: a button for each tag, in its color, and for each condition, then + Filter. A
  // click moves a button from shown to hidden ✕, to shown alone ✓, and back. A right click on a
  // condition opens its editor.
  let closeEditor = () => {}
  const drawHeader = () => {
    const mark = (show: string) => (show === 'hide' ? ' ✕' : show === 'only' ? ' ✓' : '')
    const turnTag = (name: string) => {
      const next = STEP[tags[name] ?? 'show']
      if (next === 'show') delete tags[name]
      else tags[name] = next
      writeFilters()
    }
    const turnCondition = (i: number) => {
      conditions[i] = { ...conditions[i], show: STEP[conditions[i].show] ?? 'show' }
      writeFilters()
    }
    const add = () =>
      pick('Filter by', keys.map(k => ({ label: k.key, value: k.key })), key => {
        conditions.push({ key, text: '', from: '', to: '', show: 'only' })
        writeFilters()
        openEditor(conditions.length - 1)
      })
    render(html`
      <div class="toolbar">
        <input class="field" placeholder="Filter" spellcheck="false" title="Words separated by commas: run, -old" @input=${search}>
        <div class="buttons">
          <button class="button" title="Group by" @click=${(event: Event) => openGroup((event.currentTarget as HTMLElement).getBoundingClientRect())}>Group by: ${kinds.filter(grouped).map(k => k.label).join(', ') || 'None'}</button>
          <button class="button" title="Sort" @click=${openSort}>Sort: ${state.sort || 'None'}</button>
        </div>
      </div>
      <div class="toolbar">
        ${known.map(({ name, color }) => html`<button class="chip ${tags[name] ?? 'show'}" style="--chip: ${color}" @click=${() => turnTag(name)}>${name}${mark(tags[name])}</button>`)}
        ${conditions.map((c, i) => html`<button class="chip ${c.show}" title="Right-click to change" data-condition=${i} @click=${() => turnCondition(i)}
          @contextmenu=${(event: Event) => (event.preventDefault(), openEditor(i))}>${conditionText(c)}${mark(c.show)}</button>`)}
        <button class="chip add" title="Filter by a metadata key" @click=${add}>+ Filter</button>
      </div>`, header)
  }
  // The editor of the condition `i`, below its button: a range for the values that Julia compares,
  // as numbers and dates, or else a text that the values contain; and Remove.
  const openEditor = (i: number) => {
    closeEditor()
    const c = conditions[i]
    const range = keys.find(k => k.key === c.key)?.range ?? false
    const input = (name: 'text' | 'from' | 'to' | 'sql', placeholder: string) => {
      const box = document.createElement('input')
      box.className = 'field'
      box.placeholder = placeholder
      box.value = c[name] ?? ''
      box.spellcheck = false
      box.oninput = () => {
        conditions[i] = { ...conditions[i], [name]: box.value }
        writeFilters()
      }
      return box
    }
    const title = Object.assign(document.createElement('div'), { className: 'tree-menu-word', textContent: c.sql === undefined ? c.key : 'SQL condition' })
    const fields = c.sql !== undefined ? [input('sql', 'pulse >= 2')] : range ? [input('from', 'From'), input('to', 'To')] : [input('text', 'Contains')]
    const remove = button('Remove', () => (conditions.splice(i, 1), writeFilters(), closeEditor()))
    const rect = header.querySelector(`[data-condition="${i}"]`)!.getBoundingClientRect()
    closeEditor = menu(rect.left, rect.bottom + 2, [title, ...fields, remove])
    fields[0].focus()
  }

  // Select the items that pass the filters, from every line of the tree.
  // TODO(scale): the read gives every line; ask the host for the ids that pass instead.
  const selectPassing = async () => {
    const found = await output(rt, view.output, { range: [0, list.total], columns: ['id', 'passes'] })
    if (found) list.choose([...new Set<string>(found.items.toArray().filter((row: any) => row.passes).map((row: any) => String(row.id)))])
  }

  // The menu of a group: Select members.
  // TODO: put tags on the items, as the menu of the earlier tree did.
  lines.oncontextmenu = event => {
    const div = (event.target as HTMLElement).closest<HTMLElement>('.tree-line')
    const line = div && shown[Number(div.dataset.line) - first]
    if (!line?.group) return
    event.preventDefault()
    const close = menu(event.clientX, event.clientY, [
      button('Select members', async () => {
        close()
        const found = await output(rt, view.output, { group: line.id, range: [0, line.count], columns: ['id'] })
        if (found) list.choose(idsOf(found.items))
      }),
    ])
  }

  // Select the next line whose label starts with the typed letters, from the cursor on and around the end.
  // TODO(scale): the search reads the labels of the tree page by page; search in the host instead.
  const jump = async (letter: string) => {
    clearTimeout(typing)
    typing = window.setTimeout(() => (typed = ''), 700)
    const total = list.total
    const start = Math.max(list.cursor, 0) + (typed ? 0 : 1)
    typed += letter.toLowerCase()
    // `typed` can be empty again before the host answers, and every label starts with an empty text.
    const letters = typed
    for (let searched = 0; searched < total; ) {
      const at = (start + searched) % total
      const end = Math.min(at + 1000, total)
      const labels = await output(rt, view.output, { range: [at, end], columns: ['label'] })
      const found = labels ? labels.items.toArray().findIndex((row: any) => String(row.label).toLowerCase().startsWith(letters)) : -1
      if (found >= 0) return list.select(at + found)
      searched += end - at
    }
  }

  // The badge shows the number of failed reads and what the tree does with them.
  let failures = 0
  const drawBadge = () => {
    const failed = state.failed ?? 'hide'
    badge.textContent = `failed ${failures.toLocaleString('en-US')} ${MARK[failed] ?? ''}`.trimEnd()
    badge.title = failed === 'hide' ? 'Hidden' : failed === 'only' ? 'Only' : 'Shown'
    badge.classList.toggle('on', failed !== 'hide')
  }
  badge.onclick = () => view.write({ failed: NEXT[state.failed ?? 'hide'] ?? 'hide' })
  view.follow(['failed'], drawBadge)
  rt.subscribe('failed', async () => {
    const batch = await rt.read('failed', { range: [0, 0] })
    failures = batch.kind === 'items' ? batch.total : 0
    drawBadge()
  })

  // The inbox: the lines on screen of the address `inbox`. It closes while it holds no source item.
  // TODO: select a source item of the inbox, which reads it first.
  const inboxLines = inbox.querySelector<HTMLElement>('.tree-lines')!
  const inboxSpacer = inbox.querySelector<HTMLElement>('.tree-spacer')!
  // The host can answer a later read of the inbox first: only the last read is drawn.
  let inboxReads = 0
  const drawInbox = async () => {
    if (!inbox.hidden && !inboxList.clientHeight) return
    const read = ++inboxReads
    const visible = around(inboxList, inboxList.scrollTop, LINE_HEIGHT)
    const batch = await rt.read('inbox', { range: visible })
    if (batch.kind !== 'items' || read !== inboxReads) return
    inbox.hidden = batch.total === 0
    inbox.querySelector('.tree-separator')!.textContent = `Inbox (${batch.total.toLocaleString('en-US')})`
    inboxSpacer.style.height = `${batch.total * LINE_HEIGHT}px`
    inboxLines.style.top = `${visible[0] * LINE_HEIGHT}px`
    place(inboxLines, batch.table.toArray().map(toLine), visible[0])
  }
  inboxList.onscroll = drawInbox
  // The inbox draws again once it has its height: when it opens, and when the tree shows again.
  new ResizeObserver(drawInbox).observe(inboxList)
  rt.subscribe('inbox', drawInbox)
  lines.onclick = event => {
    const target = event.target as HTMLElement
    const line = target.closest<HTMLElement>('.tree-line')
    if (!line) return
    if (target.closest('.tree-twisty') && line.classList.contains('group')) return toggle(shown[Number(line.dataset.line) - first])
    list.select(Number(line.dataset.line), howOf(event))
  }
  // The keys of the tree besides Up and Down: Cmd or Ctrl and A selects the items that pass the
  // filters, Right and Left open, close and move between groups, and letters jump to a label.
  const keydown = (event: KeyboardEvent): boolean => {
    if ((event.metaKey || event.ctrlKey) && !event.altKey && event.code === 'KeyA') return (selectPassing(), true)
    if (event.altKey || event.metaKey || event.ctrlKey) return false
    const cursor = list.cursor
    const line = shown[cursor - first]
    if (event.key === 'ArrowRight' && line) {
      // Expand a collapsed group, and move into an expanded one.
      line.group && !line.expanded ? toggle(line) : list.select(cursor + 1)
    } else if (event.key === 'ArrowLeft' && line) {
      // Collapse an expanded group, and move from any other line to the group above it.
      let above = cursor - first - 1
      while (above >= 0 && shown[above].depth >= line.depth) above--
      if (line.expanded) toggle(line)
      else if (above >= 0) list.select(first + above)
    } else if (event.key.length === 1 && (event.key !== ' ' || typed)) {
      jump(event.key)
    } else return false
    return true
  }

  // The host makes the lines from these states, so the tree reads them again after each change of one.
  view.follow(['expanded', 'collapsed', 'sort', 'groupby', 'filter', 'search', 'failed'], draw)
  // The states can come in any order, and the text field has to be there for the state `search`.
  drawHeader()
  view.follow(['sort'], drawHeader)
  view.follow(['groupby'], drawHeader)
  rt.subscribe('grouptypes', async () => {
    const batch = await rt.read('grouptypes')
    kinds = batch.kind === 'table' ? batch.table.toArray().map(row => ({ kind: String(row.kind), label: String(row.label), groupby: Boolean(row.groupby) })) : []
    drawHeader()
  })
  view.follow(['filter'], () => {
    // The parts of a filter that this window wrote stay as the user edits them.
    if (state.filter === filter) return
    filter = state.filter ?? ''
    const found = readFilter(filter)
    tags = found.tags
    conditions = [...found.conditions, ...conditions.filter(c => c.show === 'show')]
    drawHeader()
  })
  // The text field keeps what the user types while it has the keyboard.
  view.follow(['search'], () => {
    const field = header.querySelector<HTMLInputElement>('.field')!
    if (document.activeElement !== field) field.value = state.search ?? ''
  })
  // The tags and the metadata keys of the workspace, which the filter bar and the Sort menu offer.
  rt.subscribe('tags', async () => {
    const batch = await rt.read('tags')
    known = batch.kind === 'table' ? batch.table.toArray().map(row => ({ name: String(row.name), color: String(row.color) })) : []
    drawHeader()
  })
  rt.subscribe('metadata', async () => {
    const batch = await rt.read('metadata')
    keys = batch.kind === 'table' ? batch.table.toArray().map(row => ({ key: String(row.key), range: Boolean(row.range), number: Boolean(row.number) })) : []
  })
})
