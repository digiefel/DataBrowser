// The picker: a list that filters as the user types, with fuzzy matching, and runs with Enter.
// Every list that the user picks from uses it: the command palette and the list of views.

import { phone } from './phone'

/**
 * One line of the picker: `label` and `detail` are matched against the typed text, and `detail` and
 * `hint` are shown at the right. The choices of one `group` are listed together under its name, in
 * the order of the first choice of each group. Choices of one group with the same label are one line
 * `label ›`. Enter on it shows `label ›` in the text field and lists those choices by their detail,
 * until Backspace in the empty field. Typed text lists them too, as `label › detail`.
 */
export type Choice<T> = { label: string; detail?: string; hint?: string; group?: string; value: T }

/**
 * Match the letters of `query` in `text`, in order and with gaps. Returns the places of the
 * matched letters and a score that is higher when they are adjacent or start a word. Of the places
 * where the first letter appears, the one with the best score wins.
 */
export function fuzzy(query: string, text: string): { score: number; at: number[] } | undefined {
  const lower = text.toLowerCase()
  const letters = [...query.toLowerCase().replace(/\s/g, '')]
  if (!letters.length) return { score: -text.length / 100, at: [] }
  let best: { score: number; at: number[] } | undefined
  for (let start = lower.indexOf(letters[0]); start >= 0; start = lower.indexOf(letters[0], start + 1)) {
    const at: number[] = []
    let score = -text.length / 100
    for (const letter of letters) {
      const from = at.length ? at[at.length - 1] + 1 : start
      const i = lower.indexOf(letter, from)
      if (i < 0) return best
      score += at.length && i === from ? 3 : i === 0 || /[\s.\-_/]/.test(lower[i - 1]) || text[i] !== lower[i] ? 2 : 0
      at.push(i)
    }
    if (!best || score > best.score) best = { score, at }
  }
  return best
}

/**
 * Show `choices` under a text field, and call `chosen` with the value of the one that the user picks. `over`, when given, is called
 * with the value of each choice that the arrow keys or the typed text reach, and without a value on a label that several choices
 * share and when the user picks none.
 * `now` holds the values in use: each list starts at the one that it has.
 */
export function pick<T>(placeholder: string, choices: Choice<T>[], chosen: (value: T) => void, over?: (value?: T) => void, now: T[] = []) {
  const before = document.activeElement as HTMLElement | null
  const picker = document.createElement('db-picker')
  const panel = document.createElement('div')
  const field = document.createElement('label')
  const crumb = document.createElement('span')
  const input = document.createElement('input')
  const list = document.createElement('ul')
  crumb.className = 'crumb'
  input.placeholder = placeholder
  input.spellcheck = false
  field.append(crumb, input)
  panel.append(field, list)
  picker.append(panel)
  // The user watches the windows behind the list while they show each choice.
  if (over) picker.className = 'clear'

  // The lines that the arrow keys go through: a choice, or a label that several choices share.
  let shown: (Choice<T> | Opened)[] = []
  let current = 0
  // The label that the list shows the choices of, with their group.
  type Opened = { group: string; label: string }
  let opened: Opened | undefined

  const startAt = (lines: Choice<T>[]) => (current = Math.max(0, lines.findIndex(choice => now.includes(choice.value))))

  // The keyboard focus returns to where it was before the picker opened.
  const close = (choice?: Choice<T>) => {
    picker.remove()
    before?.focus()
    if (choice) chosen(choice.value)
    else over?.()
  }
  // Enter picks a choice, or lists the choices of a label.
  const enter = (line: Choice<T> | Opened | undefined) => {
    if (!line || 'value' in line) return close(line)
    opened = line
    crumb.textContent = `${line.label} ›`
    input.value = ''
    // A click took the keyboard focus from the text field.
    if (!phone) input.focus()
    startAt(choices.filter(choice => (choice.group ?? '') === line.group && choice.label === line.label))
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
  const key = (choice: Choice<T>) => `${choice.group ?? ''}\n${choice.label}`
  const counts = new Map<string, number>()
  for (const choice of choices) counts.set(key(choice), (counts.get(key(choice)) ?? 0) + 1)
  const draw = () => {
    // Inside a label, the typed text matches the detail alone.
    const within = opened && choices.filter(choice => (choice.group ?? '') === opened!.group && choice.label === opened!.label)
    const matches = (within ?? choices)
      .map(choice => ({ choice, match: fuzzy(input.value, within ? (choice.detail ?? '') : `${choice.label} ${choice.detail ?? ''}`) }))
      .filter(entry => entry.match)
      .sort((a, b) => groups.indexOf(a.choice.group ?? '') - groups.indexOf(b.choice.group ?? '') || (input.value ? b.match!.score - a.match!.score : 0))
    // Without typed text, the first choice of a shared label stands for all of them.
    const lines = matches.filter(({ choice }, i) => within || input.value || counts.get(key(choice)) === 1 || matches.findIndex(other => key(other.choice) === key(choice)) === i)
    shown = []
    current = Math.min(current, Math.max(0, lines.length - 1))
    list.replaceChildren(
      ...lines.flatMap(({ choice, match }, i) => {
        const item = document.createElement('li')
        item.dataset.index = String(i)
        item.className = i === current ? 'current' : ''
        const shared = counts.get(key(choice))! > 1
        if (within) item.append(marked('label', choice.detail ?? '', match!.at, 0))
        else if (shared && !input.value) {
          item.append(Object.assign(document.createElement('span'), { className: 'label', textContent: `${choice.label} ›` }))
          shown.push({ group: choice.group ?? '', label: choice.label })
          return [item]
        } else {
          item.append(marked('label', choice.label, match!.at, 0))
          if (shared) item.append(Object.assign(document.createElement('span'), { className: 'step', textContent: '›' }), marked('label', choice.detail ?? '', match!.at, choice.label.length + 1))
          else if (choice.detail) item.append(marked('detail', choice.detail, match!.at, choice.label.length + 1))
        }
        if (choice.hint) item.append(Object.assign(document.createElement('kbd'), { textContent: choice.hint }))
        shown.push(choice)
        const group = choice.group ?? ''
        const first = !within && group && (i === 0 || (lines[i - 1].choice.group ?? '') !== group)
        return first ? [Object.assign(document.createElement('li'), { className: 'group', textContent: group }), item] : [item]
      }),
    )
    list.querySelector('li.current')?.scrollIntoView({ block: 'nearest' })
    const line = shown[current]
    over?.(line && 'value' in line ? line.value : undefined)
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
    else if (event.key === 'Backspace' && opened && !input.value) {
      opened = undefined
      crumb.textContent = ''
      current = 0
      draw()
    }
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
  if (choices.every(choice => counts.get(key(choice)) === 1)) startAt(choices)
  draw()
  // On a phone, the keyboard would cover the choices. It comes with a tap on the field.
  if (!phone) input.focus()
}
