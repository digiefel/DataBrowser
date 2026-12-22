// The picker: a list that filters as the user types, with fuzzy matching, and runs with Enter.
// Every list that the user picks from uses it: the command palette and the list of views.

/**
 * One line of the picker: `label` and `detail` are matched against the typed text, and `detail` and
 * `hint` are shown at the right. The choices of one `group` are listed together under its name, in
 * the order of the first choice of each group. Choices of one group with the same label are one line
 * with a ›: Enter types the label, and the line opens to list them, as it does whenever the typed
 * text matches some of them.
 */
export type Choice<T> = { label: string; detail?: string; hint?: string; group?: string; value: T }

/**
 * Match the letters of `query` in `text`, in order and with gaps. Returns the places of the
 * matched letters and a score that is higher when they are adjacent or start a word.
 */
export function fuzzy(query: string, text: string): { score: number; at: number[] } | undefined {
  const lower = text.toLowerCase()
  const at: number[] = []
  let score = -text.length / 100
  for (const letter of query.toLowerCase().replace(/\s/g, '')) {
    const from = at.length ? at[at.length - 1] + 1 : 0
    const i = lower.indexOf(letter, from)
    if (i < 0) return
    score += at.length && i === from ? 3 : i === 0 || /[\s.\-_/]/.test(lower[i - 1]) ? 2 : 0
    at.push(i)
  }
  return { score, at }
}

/** Show `choices` under a text field, and call `chosen` with the value of the one that the user picks. */
export function pick<T>(placeholder: string, choices: Choice<T>[], chosen: (value: T) => void) {
  const before = document.activeElement as HTMLElement | null
  const picker = document.createElement('db-picker')
  const panel = document.createElement('div')
  const input = document.createElement('input')
  const list = document.createElement('ul')
  input.placeholder = placeholder
  input.spellcheck = false
  panel.append(input, list)
  picker.append(panel)

  // The lines that the arrow keys go through: a choice, or the label of choices that share it.
  let shown: (Choice<T> | string)[] = []
  let current = 0

  // The keyboard focus returns to where it was before the picker opened.
  const close = (choice?: Choice<T>) => {
    picker.remove()
    before?.focus()
    if (choice) chosen(choice.value)
  }
  // Enter on the label of several choices types it, which lists them.
  const enter = (line: Choice<T> | string | undefined) => {
    if (typeof line !== 'string') return close(line)
    input.value = `${line} `
    current = 0
    draw()
  }

  // `text` with the letters at the places `at`, counted from `offset`, marked as matched.
  const marked = (className: string, text: string, at: number[], offset: number) => {
    const span = document.createElement('span')
    span.className = className
    for (let i = 0; i < text.length; i++) {
      if (at.includes(i + offset)) span.append(Object.assign(document.createElement('b'), { textContent: text[i] }))
      else span.append(text[i])
    }
    return span
  }

  // List the choices that match the typed text, group by group, the best match first. Without
  // typed text, the choices keep their order, and the choices that share a label are one line.
  // TODO: draw only the visible lines of a list with many thousands of choices.
  const groups = [...new Set(choices.map(choice => choice.group ?? ''))]
  const draw = () => {
    type Match = { choice: Choice<T>; at: number[]; score: number }
    // The choices that match, by group and label, and how many choices each label has.
    const sets = new Map<string, Match[]>()
    const counts = new Map<string, number>()
    for (const choice of choices) {
      const match = fuzzy(input.value, `${choice.label} ${choice.detail ?? ''}`)
      const key = `${choice.group ?? ''}\n${choice.label}`
      if (!sets.has(key)) sets.set(key, [])
      if (match) sets.get(key)!.push({ choice, ...match })
      counts.set(key, (counts.get(key) ?? 0) + 1)
    }
    const best = (matches: Match[]) => Math.max(...matches.map(match => match.score))
    const order = [...sets]
      .filter(([, matches]) => matches.length)
      .sort(([, a], [, b]) => groups.indexOf(a[0].choice.group ?? '') - groups.indexOf(b[0].choice.group ?? '') || (input.value ? best(b) - best(a) : 0))

    const row = (className: string, index?: number) => {
      const item = document.createElement('li')
      item.className = className + (index === current ? ' current' : '')
      if (index !== undefined) item.dataset.index = String(index)
      return item
    }
    const choiceRow = ({ choice, at }: Match, className: string) => {
      const item = row(className, shown.length)
      shown.push(choice)
      // A choice under its label shows only its detail.
      if (className !== 'member') item.append(marked('label', choice.label, at, 0))
      if (choice.detail) item.append(marked('detail', choice.detail, at, choice.label.length + 1))
      if (choice.hint) item.append(Object.assign(document.createElement('kbd'), { textContent: choice.hint }))
      return item
    }
    shown = []
    const lines: HTMLElement[] = []
    order.forEach(([key, matches], i) => {
      const group = matches[0].choice.group ?? ''
      if (group && (i === 0 || (order[i - 1][1][0].choice.group ?? '') !== group)) lines.push(Object.assign(row('group'), { textContent: group }))
      const label = matches[0].choice.label
      if (counts.get(key) === 1) lines.push(choiceRow(matches[0], ''))
      else if (!input.value) {
        // The line of the label: Enter opens it.
        const item = row('set', shown.length)
        shown.push(label)
        item.append(Object.assign(document.createElement('span'), { className: 'label', textContent: label }), Object.assign(document.createElement('span'), { className: 'open', textContent: '›' }))
        lines.push(item)
      } else {
        const item = row('set opened')
        item.append(Object.assign(document.createElement('span'), { className: 'label', textContent: label }), Object.assign(document.createElement('span'), { className: 'open', textContent: '›' }))
        lines.push(item, ...matches.sort((a, b) => b.score - a.score).map(match => choiceRow(match, 'member')))
      }
    })
    current = Math.min(current, Math.max(0, shown.length - 1))
    for (const item of lines) if (item.dataset.index !== undefined) item.classList.toggle('current', Number(item.dataset.index) === current)
    list.replaceChildren(...lines)
    list.querySelector('li.current')?.scrollIntoView({ block: 'nearest' })
  }

  input.oninput = () => {
    current = 0
    draw()
  }
  input.onkeydown = event => {
    const step = { ArrowDown: 1, ArrowUp: -1 }[event.key]
    if (step && shown.length) {
      current = (current + step + shown.length) % shown.length
      draw()
    } else if (event.key === 'Enter') enter(shown[current])
    else if (event.key === 'Escape') close()
    else return
    event.preventDefault()
  }
  // A click on a choice picks it; a click outside the panel closes the picker.
  picker.onclick = event => {
    const item = (event.target as HTMLElement).closest('li')
    if (item?.dataset.index) enter(shown[Number(item.dataset.index)])
    else if (event.target === picker) close()
  }

  document.body.append(picker)
  draw()
  input.focus()
}
