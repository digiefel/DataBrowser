// The declaration is in Julia: kind :tree, input items, output selection, and the states of
// `TreeView`. This client draws every view of kind :tree with this renderer. The host gives the tree
// as lines, one for each item at one place of the tree, so the renderer holds only the lines on
// screen. The host also sorts and filters the tree, by the states that the header writes.
//
//     [Filter   ] [Group by: wafer] [Sort: Label ▲]   ← the states filter, groupby and sort
//     (check ✕) (2 ≤ pulse ≤ 5 ✓) + Filter    ← the states tags and conditions: shown, hidden ✕ or alone ✓
//     ▾ samples              4
//         a                  ●
//         b                  ●
//                  [failed 2 ✕]   ← the failed reads: hidden ✕, alone ✓, or shown; a click moves on
//     ─── Inbox (1,480) ───       ← the source items not read yet, from the address `inbox`
//       c.csv                ○

import './tree.css'
import { around, renderer } from './renderer'
import { pick } from './picker'
import { whole, type Reply } from './runtime'

const LINE_HEIGHT = 22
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
// A condition of the state `conditions`, as `MetadataCondition` in Julia.
type Condition = { key: string; text: string; from: string; to: string; show: string }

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

// What the tree does with the failed reads, and the next choice that a click on the badge makes.
const NEXT: Record<string, string> = { hide: 'only', only: 'show', show: 'hide' }
const MARK: Record<string, string> = { hide: '✕', only: '✓', show: '' }
// A click on a tag or a condition moves it from shown to hidden, to shown alone, and back.
const STEP: Record<string, string> = { show: 'hide', hide: 'only', only: 'show' }

// An entry of the state `sort`: the key, the name of its ordering, and `'descending'` when the last
// value comes first, as `["pulse", "magnitude", "descending"]`.
type SortEntry = string[]
const descending = (entry: SortEntry) => entry[2] === 'descending'

// The name of a key of the state `sort`.
const keyName = (key: string) => (key === 'label' ? 'Label' : key === 'id' ? 'Id' : key)

// The text of the button of a condition, as `2 ≤ pulse ≤ 5`.
const conditionText = (c: Condition) => {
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
const button = (text: string, f: (event: MouseEvent) => void, className = 'tree-button') => {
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
  // The header: the text filter, the Group by and Sort buttons, and the bar of the tags and the conditions.
  const header = document.createElement('div')
  const field = document.createElement('input')
  const groupButton = button('Group by: None', () => openGroup())
  const sortButton = button('Sort: Label ▲', () => openSort())
  const filters = document.createElement('div')
  const empty = document.createElement('div')
  header.className = 'tree-header'
  field.className = 'tree-filter'
  field.placeholder = 'Filter'
  field.spellcheck = false
  field.title = 'Words separated by commas: run, -old'
  sortButton.title = 'Sort'
  filters.className = 'tree-filters'
  empty.className = 'tree-empty'
  empty.textContent = 'No matches'
  empty.hidden = true
  groupButton.title = 'Group by'
  header.append(field, groupButton, sortButton)
  el.classList.add('tree')
  el.append(header, filters, empty, main, bar, inbox)

  let top = 0 // the scroll position to draw
  let written = 0 // the scroll position last written to the view's state
  let settling = 0 // the timer that writes the scroll position once the scroll stops
  let expanded: string[] = [] // the ids of the expanded groups, as the view's state holds them
  let collapsed: string[] = [] // the ids of the groups collapsed while the filters open them
  let sort: SortEntry[] = [['label', 'natural']] // the state sort
  let orderings: string[] = ['natural'] // the names of the orderings that an entry of sort can name
  let groupby: Record<string, boolean> = {} // the state groupby: the kinds of groups checked or unchecked
  let kinds: { kind: string; label: string; groupby: boolean }[] = [] // the kinds of the groups of the workspace
  let tags: Record<string, string> = {} // the state tags: the name of a tag, and "hide" or "only"
  let conditions: Condition[] = [] // the state conditions
  let known: { name: string; color: string }[] = [] // the tags of the workspace
  let keys: { key: string; range: boolean }[] = [] // the metadata keys of the workspace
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
        empty.hidden = total > 0 || !(field.value.trim() || Object.keys(tags).length || conditions.some(c => c.show !== 'show'))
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

  // Expand the group of `line`, or collapse it when it is open. A group that the filters open
  // collapses into the state `collapsed`. The host reads the lines after the write.
  const toggle = (line: Line) => {
    const id = line.id
    expanded = line.expanded ? expanded.filter(x => x !== id) : [...expanded, id]
    collapsed = line.expanded ? [...collapsed, id] : collapsed.filter(x => x !== id)
    rt.write(view.state.expanded, expanded)
    rt.write(view.state.collapsed, collapsed)
    draw()
  }

  // Write the tags and the conditions to the view's state. The groups collapsed under the earlier
  // filters open again under the new ones.
  const writeFilters = () => {
    rt.write(view.state.tags, tags)
    rt.write(view.state.conditions, conditions)
    if (collapsed.length) rt.write(view.state.collapsed, (collapsed = []))
    drawFilters()
    draw()
  }
  // The text filter reaches the host once the typing pauses.
  let pausing = 0
  field.oninput = () => {
    clearTimeout(pausing)
    pausing = window.setTimeout(() => {
      rt.write(view.state.filter, field.value)
      if (collapsed.length) rt.write(view.state.collapsed, (collapsed = []))
      draw()
    }, 150)
  }

  // The Sort button names the keys. Its menu has one line for each entry, by the first and then by
  // the others: the key and the ordering, which a click changes through the picker, the direction, and ×.
  const drawSort = () => {
    sortButton.textContent = `Sort: ${sort.map(entry => `${keyName(entry[0])} ${descending(entry) ? '▼' : '▲'}`).join(', ') || 'None'}`
  }
  let closeSort = () => {}
  const writeSort = () => {
    rt.write(view.state.sort, sort)
    drawSort()
    draw()
    openSort()
  }
  const choose = (chosen: (key: string) => void) =>
    pick('Sort by', ['label', 'id', ...keys.map(k => k.key)].map(key => ({ label: keyName(key), value: key })), chosen)
  const openSort = () => {
    closeSort()
    const rows = sort.map((entry, i) => {
      const [key, ordering] = entry
      const down = descending(entry)
      const entered = (key: string, ordering: string, down: boolean) => (down ? [key, ordering, 'descending'] : [key, ordering])
      const row = document.createElement('div')
      row.className = 'tree-menu-row'
      row.append(
        Object.assign(document.createElement('span'), { className: 'tree-menu-word', textContent: i === 0 ? 'by' : 'then' }),
        button(`${keyName(key)} ▾`, () => choose(next => ((sort[i] = entered(next, ordering, down)), writeSort()))),
        Object.assign(
          button(`${ordering} ▾`, () =>
            pick('Ordering', orderings.map(name => ({ label: name, value: name })), next => ((sort[i] = entered(key, next, down)), writeSort())),
          ),
          { title: 'Ordering' },
        ),
        Object.assign(button(down ? '▼' : '▲', () => ((sort[i] = entered(key, ordering, !down)), writeSort())), { title: down ? 'Descending' : 'Ascending' }),
      )
      // The only key stays: the tree has an order.
      if (sort.length > 1) row.append(button('×', () => (sort.splice(i, 1), writeSort())))
      return row
    })
    const more = button(sort.length ? '+ Then by' : '+ Sort by', () => choose(key => (sort.push([key, 'natural']), writeSort())))
    const rect = sortButton.getBoundingClientRect()
    closeSort = menu(rect.left, rect.bottom + 2, [...rows, more])
  }

  // The Group by button names the kinds of groups that the tree groups by. Its menu has a line for
  // each kind of the groups of the workspace, with a checkmark when the tree groups by it: as the
  // state groupby says, or else as the project says.
  const grouped = (k: { kind: string; groupby: boolean }) => groupby[k.kind] ?? k.groupby
  const drawGroup = () => {
    groupButton.textContent = `Group by: ${kinds.filter(grouped).map(k => k.label).join(', ') || 'None'}`
  }
  let closeGroup = () => {}
  const openGroup = () => {
    closeGroup()
    const rows = kinds.map(k =>
      button(`${grouped(k) ? '✓' : '\u2003'} ${k.label}`, () => {
        groupby = { ...groupby, [k.kind]: !grouped(k) }
        rt.write(view.state.groupby, groupby)
        drawGroup()
        draw()
        openGroup()
      }),
    )
    const none = Object.assign(document.createElement('div'), { className: 'tree-menu-word', textContent: 'No groups' })
    const rect = groupButton.getBoundingClientRect()
    closeGroup = menu(rect.left, rect.bottom + 2, rows.length ? rows : [none])
  }

  // The filter bar: a button for each tag, in its color, and for each condition, then + Filter. A
  // click moves a button from shown to hidden ✕, to shown alone ✓, and back. A right click on a
  // condition opens its editor.
  let closeEditor = () => {}
  const drawFilters = () => {
    const mark = (show: string) => (show === 'hide' ? ' ✕' : show === 'only' ? ' ✓' : '')
    const tagButtons = known.map(tag => {
      const show = tags[tag.name] ?? 'show'
      const b = button(tag.name + mark(show), () => {
        const next = STEP[show]
        if (next === 'show') delete tags[tag.name]
        else tags[tag.name] = next
        writeFilters()
      }, `tree-chip ${show}`)
      b.style.setProperty('--chip', tag.color)
      return b
    })
    const conditionButtons = conditions.map((c, i) => {
      const b = button(conditionText(c) + mark(c.show), () => ((conditions[i] = { ...c, show: STEP[c.show] ?? 'show' }), writeFilters()), `tree-chip ${c.show}`)
      b.title = 'Right-click to change'
      b.oncontextmenu = event => (event.preventDefault(), openEditor(i))
      return b
    })
    const add = button('+ Filter', () =>
      pick('Filter by', keys.map(k => ({ label: k.key, value: k.key })), key => {
        conditions.push({ key, text: '', from: '', to: '', show: 'only' })
        writeFilters()
        openEditor(conditions.length - 1)
      }),
    )
    add.title = 'Filter by a metadata key'
    filters.replaceChildren(...tagButtons, ...conditionButtons, add)
  }
  // The editor of the condition `i`, below its button: a range for the values that Julia compares,
  // as numbers and dates, or else a text that the values contain; and Remove.
  const openEditor = (i: number) => {
    closeEditor()
    const c = conditions[i]
    const range = keys.find(k => k.key === c.key)?.range ?? false
    const input = (name: 'text' | 'from' | 'to', placeholder: string) => {
      const box = document.createElement('input')
      box.className = 'tree-filter'
      box.placeholder = placeholder
      box.value = c[name]
      box.spellcheck = false
      box.oninput = () => {
        conditions[i] = { ...conditions[i], [name]: box.value }
        writeFilters()
      }
      return box
    }
    const title = Object.assign(document.createElement('div'), { className: 'tree-menu-word', textContent: c.key })
    const fields = range ? [input('from', 'From'), input('to', 'To')] : [input('text', 'Contains')]
    const remove = button('Remove', () => (conditions.splice(i, 1), writeFilters(), closeEditor()))
    const rect = filters.children[known.length + i].getBoundingClientRect()
    closeEditor = menu(rect.left, rect.bottom + 2, [title, ...fields, remove])
    fields[0].focus()
  }

  // Select the items that pass the filters, from every line of the tree.
  // TODO(scale): the read gives every line; ask the host for the ids that pass instead.
  const selectPassing = async () => {
    const batch = await rt.read(view.inputs.items, { columns: ['id', 'passes'] })
    if (batch.kind !== 'items') return
    selected = [...new Set(batch.table.toArray().filter(row => row.passes).map(row => String(row.id)))]
    rt.write(view.outputs.selection, selected)
    draw()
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
        const batch = await rt.read(view.inputs.items, { group: line.id, columns: ['id'] })
        if (batch.kind !== 'items') return
        selected = [...new Set(batch.table.toArray().map(row => String(row.id)))]
        rt.write(view.outputs.selection, selected)
        draw()
      }),
    ])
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
    if (target.closest('.tree-twisty') && line.classList.contains('group')) return toggle(shown[Number(line.dataset.line) - first])
    select(Number(line.dataset.line), event.shiftKey ? 'range' : event.metaKey || event.ctrlKey ? 'toggle' : 'one')
  }
  // The window has the keyboard focus, so the keys arrive there.
  const parent = el.parentElement
  const pressed = (event: KeyboardEvent) => {
    if (!el.isConnected) return parent?.removeEventListener('keydown', pressed)
    // A text field takes its own keys.
    if ((event.target as HTMLElement).closest('input')) return
    if ((event.metaKey || event.ctrlKey) && !event.altKey && event.code === 'KeyA') {
      event.preventDefault()
      return selectPassing()
    }
    if (event.altKey || event.metaKey || event.ctrlKey) return
    const line = shown[cursor - first]
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      select(Math.min(Math.max(cursor + (event.key === 'ArrowDown' ? 1 : -1), 0), total - 1), event.shiftKey ? 'range' : 'one')
    } else if (event.key === 'ArrowRight' && line) {
      // Expand a collapsed group, and move into an expanded one.
      line.group && !line.expanded ? toggle(line) : select(cursor + 1)
    } else if (event.key === 'ArrowLeft' && line) {
      // Collapse an expanded group, and move from any other line to the group above it.
      let above = cursor - first - 1
      while (above >= 0 && shown[above].depth >= line.depth) above--
      if (line.expanded) toggle(line)
      else if (above >= 0) select(first + above)
    } else if (event.key.length === 1 && (event.key !== ' ' || typed)) {
      jump(event.key)
    } else return
    event.preventDefault()
  }
  parent?.addEventListener('keydown', pressed)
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
  // The order and the filters can change in the host too. The text field keeps what the person
  // types while it has the keyboard.
  rt.subscribe(view.state.collapsed, async () => (collapsed = ids(await rt.read(view.state.collapsed))))
  rt.subscribe(view.state.sort, async () => {
    sort = ((whole(await rt.read(view.state.sort)) as unknown[][] | null) ?? []).map(entry => entry.map(String))
    drawSort()
  })
  rt.subscribe('orderings', async () => {
    const batch = await rt.read('orderings')
    orderings = batch.kind === 'table' ? batch.table.toArray().map(row => String(row.name)) : orderings
  })
  rt.subscribe(view.state.groupby, async () => {
    groupby = { ...((whole(await rt.read(view.state.groupby)) as Record<string, boolean> | null) ?? {}) }
    drawGroup()
  })
  rt.subscribe('grouptypes', async () => {
    const batch = await rt.read('grouptypes')
    kinds = batch.kind === 'table' ? batch.table.toArray().map(row => ({ kind: String(row.kind), label: String(row.label), groupby: Boolean(row.groupby) })) : []
    drawGroup()
  })
  rt.subscribe(view.state.filter, async () => {
    const text = String(whole(await rt.read(view.state.filter)) ?? '')
    if (document.activeElement !== field) field.value = text
  })
  rt.subscribe(view.state.tags, async () => {
    tags = { ...((whole(await rt.read(view.state.tags)) as Record<string, string> | null) ?? {}) }
    drawFilters()
  })
  rt.subscribe(view.state.conditions, async () => {
    conditions = ((whole(await rt.read(view.state.conditions)) as Condition[] | null) ?? []).map(c => ({ ...c }))
    drawFilters()
  })
  // The tags and the metadata keys of the workspace, which the filter bar and the Sort menu offer.
  rt.subscribe('tags', async () => {
    const batch = await rt.read('tags')
    known = batch.kind === 'table' ? batch.table.toArray().map(row => ({ name: String(row.name), color: String(row.color) })) : []
    drawFilters()
  })
  rt.subscribe('metadata', async () => {
    const batch = await rt.read('metadata')
    keys = batch.kind === 'table' ? batch.table.toArray().map(row => ({ key: String(row.key), range: Boolean(row.range) })) : []
  })
  // Start from the scroll position kept in the view's state, when the host has one.
  // TODO: two windows of one view should each keep their own scroll position.
  rt.read(view.state.scrollTop)
    .then(batch => (top = written = Number(whole(batch) ?? 0)))
    .catch(() => {})
    .finally(() => rt.subscribe(view.inputs.items, draw))
})
