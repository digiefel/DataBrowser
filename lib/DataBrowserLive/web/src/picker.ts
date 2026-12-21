// The picker: a list that filters as the user types, with fuzzy matching, and runs with Enter.
// Every list that the user picks from uses it: the command palette and the list of views.

/**
 * One line of the picker: `label` and `detail` are matched against the typed text, `hint` is shown at
 * the right. The choices of one `group` are listed together under its name, in the order of the
 * first choice of each group.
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

  let shown: Choice<T>[] = []
  let current = 0

  // The keyboard focus returns to where it was before the picker opened.
  const close = (choice?: Choice<T>) => {
    picker.remove()
    before?.focus()
    if (choice) chosen(choice.value)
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
  // typed text, the choices keep their order.
  // TODO: draw only the visible lines of a list with many thousands of choices.
  const groups = [...new Set(choices.map(choice => choice.group ?? ''))]
  const draw = () => {
    const matches = choices
      .map(choice => ({ choice, match: fuzzy(input.value, `${choice.label} ${choice.detail ?? ''}`) }))
      .filter(entry => entry.match)
      .sort((a, b) => groups.indexOf(a.choice.group ?? '') - groups.indexOf(b.choice.group ?? '') || (input.value ? b.match!.score - a.match!.score : 0))
    shown = matches.map(entry => entry.choice)
    current = Math.min(current, Math.max(0, shown.length - 1))
    list.replaceChildren(
      ...matches.flatMap(({ choice, match }, i) => {
        const item = document.createElement('li')
        item.dataset.index = String(i)
        item.className = i === current ? 'current' : ''
        item.append(marked('label', choice.label, match!.at, 0))
        if (choice.detail) item.append(marked('detail', choice.detail, match!.at, choice.label.length + 1))
        if (choice.hint) item.append(Object.assign(document.createElement('kbd'), { textContent: choice.hint }))
        const group = choice.group ?? ''
        const first = group && (i === 0 || (matches[i - 1].choice.group ?? '') !== group)
        return first ? [Object.assign(document.createElement('li'), { className: 'group', textContent: group }), item] : [item]
      }),
    )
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
    } else if (event.key === 'Enter') close(shown[current])
    else if (event.key === 'Escape') close()
    else return
    event.preventDefault()
  }
  // A click on a choice picks it; a click outside the panel closes the picker.
  picker.onclick = event => {
    const item = (event.target as HTMLElement).closest('li')
    if (item?.dataset.index) close(shown[Number(item.dataset.index)])
    else if (event.target === picker) close()
  }

  document.body.append(picker)
  draw()
  input.focus()
}
