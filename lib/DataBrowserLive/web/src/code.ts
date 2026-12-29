// The declaration is in Julia: kind :code, input code. The input follows the address of the code: that
// of another view, `views/<view id>/code`, or a file of the project, such as `files/plots/plot.jl`. The output of
// the view has the field `pieces`, a list of pieces of code, each with its file, the line where it starts, its text, its
// variables, and what each part of the text is, such as a keyword or a string, which the host reads with Julia's own parser:
//
//     views/<view id>/output ──▶ show ──▶ the place of each piece, then line numbers and code
//
// The variables whose value the host can give are underlined. A click on one shows its value, and
// another click hides it. The state `views` says which variables are open, so every window of the view opens the
// same ones. A value that fits in one line stands at the end of the line of its variable, also a list or a matrix of numbers, as a small
// drawing of it. Any other stands below the line:
//
//     12   total = sum(data)   48.2           click ──▶ views/<view id>/state/views/2%2Ftotal = a SmartView
//          ─────                                                │
//     13   smooth = DataFrame(…)                                ▼
//          ──────                                views/<view id>/output/shown/2%2Ftotal, whose reply has the
//        ┌─────────────────────────────┐         text of the line under `shown.line`, or null
//        │ smooth   DataFrame  900 × 2 │
//        │ …                           │
//        └─────────────────────────────┘
//
// A click on a value at the end of a line chooses a data view for it, which then shows it below.
//
// A part of the code can have a view of its own, which an extension of the code view gives it, such as the `9` in `width = 9` in the
// package DataBrowserWidgets. It has a gray background, and can have a sample after it, such as the color of `:crimson`. A click opens its view below the
// line, drawn by the renderer or the mod for its type. The states of this view are in the code, so when the view writes them, the host changes the code. Each
// window opens its own views:
//
//     14   width = 12              the slider moves ──▶ request `part.change` at `files/<path>` {version, first, last, state: {text: '12'}, trial: true}
//                                                       the plot draws with 12, and the file still has 9
//        0 ─────●────── 18
//                                  the user lets go ──▶ the same request without `trial`: the file has 12
//
// The wire in the title bar chooses the view whose code to show, and the button above the code chooses a file of
// the project.
//
// TODO: typing in the code, with completions from the host. The host
// already saves a text that a client writes to the address of the file, `files/<path>`.

import { dataView, element, pickView } from './data'
import { sketch } from './sketch'
import { pick } from './picker'
import { RENDERER_CHANGED } from './mods'
import { renderer, renderers, type View } from './renderer'
import { followOutput } from './state'
import { at, output, whole } from './runtime'
import type { Workspace } from './runtime'

// The files that hold code or other text to read. A project can also hold its data, whose files this leaves out.
const TEXT = /\.(jl|toml|js|mjs|ts|html|css|md|typ|py|sql|json|txt)$/i

// List the files and folders in `folder`, such as `plots/`, and call `chosen` with the path of the file that the user
// picks. A picked folder lists its own files. The host lists one folder at a time, since a folder of data can be very large.
async function choose(ws: Workspace, folder: string, chosen: (file: string) => void) {
  const names: string[] = whole(await ws.read(`files/${folder}`))
  const above = folder && [{ label: '../', value: folder.replace(/[^/]+\/$/, '') }]
  const listed = names.filter(name => name.endsWith('/') || TEXT.test(name)).map(name => ({ label: name, value: folder + name }))
  pick(folder ? `File in ${folder}` : 'File of the project', [...listed, ...(above || [])], path => {
    if (!path || path.endsWith('/')) choose(ws, path, chosen)
    else chosen(path)
  })
}

// `colors` holds, for each colored part of `text`, its first and last character, counted from 1, and its kind. `variables`
// holds the place of each variable in the same way, and its path, such as `2/total`. `start` is the place of the text in the file.
type Piece = { file: string; version: string; line: number; start: number; text: string; variables: [number, number, string][]; colors: [number, number, string][]; parts: Part[] }

// A part of the code with a view, as `CodePart` in Julia describes it: its first and last character, counted from 1, its name, its sample, and either the text
// that a click writes in its place, or the view that a click opens, with its states.
type Part = { first: number; last: number; name: string; sample: string; click: string | null; type: string; kind: string; state: Record<string, unknown> }

// Whether this client can draw the view of `part`. It cannot before the mod of the view has loaded.
const drawable = (part: Part) => part.click !== null || renderers.has(part.kind)

// A part has a path too, so that it can be open as a variable is: `=0.3` is the fourth part of the first piece.
const partPath = (piece: number, part: number) => `=${piece}.${part}`

// What `sample` shows: a color, the colors of a colormap, the dashes and gaps of a line, or a character such as ★.
function sampleOf(sample: string): HTMLElement {
  const colors = sample.startsWith('#') ? sample.split(' ') : []
  const shown = element('span', `sample${colors.length > 1 ? ' gradient' : colors.length ? ' square' : ''}`)
  if (colors.length) shown.style.background = colors.length > 1 ? `linear-gradient(to right, ${colors.join(', ')})` : sample
  else if (/^[\d ]+$/.test(sample)) {
    const dashes = sample.split(' ').map(length => 2 * Number(length)).join(' ')
    shown.innerHTML = `<svg width="48" height="8"><line x1="0" y1="4" x2="48" y2="4" stroke="currentColor" stroke-width="2" stroke-dasharray="${dashes}"/></svg>`
  } else shown.textContent = sample
  return shown
}

// The lines of `piece`, the `number`th, as groups that each end after a line with an open variable or part, after the line `failed`, or at the last line: the
// number of the first line, counted from 0, the code, and the open paths of the last line. The code has a `span` for each
// colored part, whose class is the kind, and for each variable and part, with its path.
function groups({ text, colors, variables, parts }: Piece, number: number, open: (path: string) => boolean, failed?: number) {
  // The host counts characters as Julia does. A character such as 𝑥 takes two places in a JavaScript string.
  const characters = [...text]
  if (characters.at(-1) === '\n') characters.pop()
  // A part such as `9` or `:crimson` keeps its color.
  const kindAt = (part: Part) => colors.filter(([first, last]) => first >= part.first && last === part.last).map(([, , kind]) => kind).slice(0, 1)
  // Characters of a name have no color of their own. A part such as `(:gray, 0.5)` has colors inside it, which it replaces.
  const marks = [
    ...parts.flatMap((part, i) => (drawable(part) ? [{ first: part.first, last: part.last, className: ['part', ...kindAt(part)].join(' '), path: partPath(number, i) }] : [])),
    ...variables.map(([first, last, path]) => ({ first, last, className: 'variable', path })),
    ...colors.map(([first, last, className]) => ({ first, last, className, path: '' })),
  ].sort((a, b) => a.first - b.first)
  const found: { first: number; code: HTMLElement; open: string[] }[] = []
  let group = { first: 0, code: document.createElement('pre'), open: [] as string[] }
  let line = 0
  // Add the characters from `from` to `to`, which `className` and `path` describe when they are part of a mark.
  const add = (from: number, to: number, className = '', path = '') => {
    for (let start = from; start < to; ) {
      const newline = characters.indexOf('\n', start)
      const end = newline < 0 || newline >= to ? to : newline
      const part = characters.slice(start, end).join('')
      if (!className) group.code.append(part)
      else {
        const span = element('span', className, part)
        if (path) Object.assign(span.dataset, { path })
        group.code.append(span)
      }
      start = end
      if (end === to) break
      line++
      start++
      if (group.open.length || line - 1 === failed) {
        found.push(group)
        group = { first: line, code: document.createElement('pre'), open: [] }
      } else group.code.append('\n')
    }
  }
  let end = 0
  for (const { first, last, className, path } of marks) {
    if (first <= end) continue
    add(end, first - 1)
    const isOpen = path !== '' && open(path)
    if (isOpen) group.open.push(path)
    add(first - 1, last, className + (isOpen ? ' open' : ''), path)
    end = last
  }
  add(end, characters.length)
  return { groups: [...found, group], lines: line + 1 }
}

// The line of `variable` in the text of its piece, counted from 0.
const lineOf = ({ text }: Piece, [first]: Piece['variables'][number]) => [...text].slice(0, first).filter(character => character === '\n').length

type ScriptError = { message: string; line: number }

// Show `pieces` in `el`, each below its place, with the number of each line in its file beside it, and with the two
// elements that `inside` gives for each open variable or part: one at the end of its line and one below it. `several` tells whether the
// line has more variables. `error` ended the last run of a script, and stands below its line, or below the code when that has no such line.
function show(el: HTMLElement, pieces: Piece[], open: (path: string) => boolean, inside: (path: string, several: boolean) => { line: HTMLElement; box: HTMLElement }, error?: ScriptError | null) {
  el.replaceChildren(
    ...pieces.map((piece, number) => {
      const { file, line } = piece
      const section = document.createElement('section')
      section.append(element('div', 'place', file ? (line > 1 ? `${file}:${line}` : file) : 'In no file yet'))
      const { groups: found, lines } = groups(piece, number, open, error ? error.line - 1 : undefined)
      found.forEach(({ first, code, open }, i) => {
        const count = (found[i + 1]?.first ?? lines) - first
        // A line with several variables says which one each value belongs to.
        const several = piece.variables.filter(variable => lineOf(piece, variable) === first + count - 1).length > 1
        const values = open.map(path => inside(path, several))
        code.append(...values.map(value => value.line))
        section.append(element('pre', 'numbers', Array.from({ length: count }, (_, n) => n + first + Number(line)).join('\n')), code, ...values.map(value => value.box))
        const last = i === found.length - 1
        if (error && (first + count === Number(error.line) || (last && !(error.line >= 1 && error.line <= lines)))) section.append(element('p', 'refused', error.message))
      })
      return section
    }),
  )
}

export default renderer('code', (el, view, ws) => {
  el.classList.add('code')
  const followed = view.follows.code ?? ''
  const file = document.createElement('button')
  const body = document.createElement('div')
  file.className = 'choose'
  file.title = 'Choose the file'
  file.textContent = followed.startsWith('files/') ? followed.slice('files/'.length) : 'Choose a file'
  el.append(file, body)
  const say = (text: string) => {
    const note = document.createElement('p')
    note.textContent = text
    body.replaceChildren(note)
  }
  file.onclick = () =>
    choose(ws, '', path => ws.write(`views/${view.id}/input/code`, `files/${path}`)).catch(error => say(error.message))
  // Each open variable, by its path: its value at the end of the line and below it, one of them hidden, and the end of the subscriptions of that value.
  const opened = new Map<string, { line: HTMLElement; box: HTMLElement; stops: (() => void)[]; again?: () => void }>()
  let views: Record<string, unknown> = {}
  // For a script, the error that ended its last run.
  let script: { error: ScriptError | null } | null = null
  let pieces: Piece[] = []
  // Each part with an open view, by its path: the part as it was when the user opened it.
  const parts = new Map<string, Part>()
  const place = (path: string) => {
    const [number, i] = path.slice(1).split('.').map(Number)
    const part = pieces[number]?.parts[i]
    return part && { piece: pieces[number], part, text: [...pieces[number].text].slice(part.first - 1, part.last).join('') }
  }
  // The changes that wait for the host, by the path of the part. While the host handles one, a newer one replaces the one that waits,
  // so a fast drag skips values and never falls behind.
  type Change = { state: Record<string, unknown>; trial: boolean } | { new: string; trial: false }
  const waiting = new Map<string, Change>()
  let sending = false
  // The versions of the files that the changes of this view made. Any other new version comes from someone else, such as an editor.
  const ownVersions = new Set<string>()
  // Done when the host has answered the change that it handles now.
  let answered: Promise<unknown> = Promise.resolve()
  // Called when the code of the view arrives again, as after a save.
  let arrived = () => {}
  const send = async (path: string, change: Change) => {
    // A value to save keeps its mark when the user moves on before it was sent.
    waiting.set(path, waiting.get(path)?.trial === false ? ({ ...change, trial: false } as Change) : change)
    if (sending) return
    sending = true
    for (const [path, change] of waiting) {
      waiting.delete(path)
      const at = place(path)
      if (!at) continue
      const { piece, part } = at
      // The host refuses the change if the file has another version now, since these characters can be other code then.
      const where = { version: piece.version, first: piece.start + part.first - 1, last: piece.start + part.last - 1 }
      // The places in the text are other ones after a save, so the next change waits for the new code.
      const code = new Promise<void>(done => (arrived = done))
      let refused: string | undefined
      const asked = ws.request(`files/${piece.file}`, 'part.change', { ...where, ...change }) as Promise<{ text: string; sample: string; version: string }>
      answered = asked.then(({ version }) => ownVersions.add(version)).catch(() => {})
      try {
        const { text, sample, version } = await asked
        // The code shows what the view stands for now, also while the file has the old value.
        const [first, ...others] = body.querySelectorAll<HTMLElement>(`.part[data-path="${path}"]`)
        if (first && place(path)?.piece.version === piece.version) {
          first.textContent = text
          showSample(first, sample)
          for (const other of others) other.replaceChildren()
        }
        if (version !== piece.version) await Promise.race([code, new Promise(done => setTimeout(done, 5000))])
      } catch (error: any) {
        refused = String(error.message ?? error)
      }
      const box = opened.get(path)?.box
      box?.querySelector(':scope > .refused')?.remove()
      if (refused) box?.append(element('p', 'refused', refused))
    }
    sending = false
  }
  const showSample = (mark: HTMLElement, sample: string) => {
    mark.querySelector('.sample')?.remove()
    if (sample) mark.append(sampleOf(sample))
  }
  // The view of the part at `path`, below its line, with a button that brings the first values back.
  const insidePart = (path: string) => {
    const { part, text } = place(path)!
    const [number, i] = path.slice(1).split('.').map(Number)
    const box = element('div', 'inside with-back')
    const back = Object.assign(element('button', 'back'), { title: `Back to ${text}`, disabled: true }) as HTMLButtonElement
    // A drawing stands in the middle of its button in every font, which the character ↺ does not.
    back.innerHTML = '<svg width="14" height="14" viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="1.4"><path d="M2.5 2v3.2h3.2M2.7 5.2A4.8 4.8 0 1 1 2.2 7.6"/></svg>'
    // What ends the view that stands in the box now, with its subscriptions.
    let stops: (() => void)[] = []
    const end = () => {
      for (const stop of stops.splice(0)) stop()
    }
    const collecting: Workspace = { ...ws, subscribe: (...given) => (stops.push(ws.subscribe(...given)), stops.at(-1)!) }
    // While a finger or a mouse button is down in the view, each new value is a trial, and the last one is saved when the user lets go.
    let pressed = false
    let tried = false
    const save = () => {
      back.disabled = JSON.stringify(state) === JSON.stringify(part.state)
      tried = shownOnly = false
      saved = { ...state }
      send(path, { state, trial: false })
    }
    box.addEventListener('pointerdown', () => (pressed = true), true)
    const release = () => {
      pressed = false
      if (tried) save()
    }
    window.addEventListener('pointerup', release, true)
    window.addEventListener('pointercancel', release, true)
    // These are the fields of its struct. TODO: a view in the code lacks the states that only its renderer declares, since the code has no place for them.
    let state = { ...part.state }
    // The states that the code had last, and whether the plot shows others, which the user only looks at.
    let saved = state
    let shownOnly = false
    // After an edit of the file by someone else, a new view takes the place of this one, and a drag in this one has no effect any more.
    let ended = false
    const show = () => {
      end()
      const followers: { names: string[]; f: () => unknown }[] = []
      const inner: View = {
        ...view, id: `${view.id}${path}`, kind: part.kind, output: at(view.output, 'parts', String(number + 1), String(i + 1), 'output'), inputs: {}, addresses: {}, follows: {}, selects: { id: '', of: 'parts' }, state,
        write(values, { trial = false } = {}) {
          if (ended) return
          Object.assign(state, values)
          for (const { names, f } of followers) if (names.some(name => name in values)) f()
          if (pressed) tried = true
          if (!pressed && !trial) return save()
          shownOnly = true
          send(path, { state: { ...state }, trial: true })
        },
        follow(names, f, part) {
          // The output is that of the values in the code, for the states that the user has moved on to.
          if (typeof names === 'string' && names.split('/')[0] === 'output') return followOutput(collecting, inner, names, f, part)
          followers.push({ names: [names].flat(), f })
          f()
          return () => {}
        },
      }
      const drawn = document.createElement('div')
      if (back.isConnected) back.previousElementSibling!.replaceWith(drawn)
      else box.append(drawn, back)
      try {
        const stop = renderers.get(part.kind)!(drawn, inner, collecting)
        if (typeof stop === 'function') stops.push(stop as () => void)
      } catch (error: any) {
        drawn.replaceChildren(element('p', 'refused', String(error.message ?? error)))
        reportError(error)
      }
    }
    back.onclick = () => {
      state = { ...part.state }
      show()
      save()
    }
    show()
    const close = () => {
      // The plot takes back the value that the user only looked at.
      if (shownOnly) send(path, { state: saved, trial: false })
      ended = true
      window.removeEventListener('pointerup', release, true)
      window.removeEventListener('pointercancel', release, true)
      end()
    }
    const added = { line: element('span', ''), box, stops: [close], again: show }
    opened.set(path, added)
    return added
  }
  const inside = (path: string, several: boolean) => {
    const before = opened.get(path)
    if (before) return before
    if (path.startsWith('=')) return insidePart(path)
    const line = element('span', 'line-value')
    const box = element('div', 'inside')
    box.hidden = line.hidden = true
    const body = document.createElement('div')
    // The path of the second place where `total` gets a value is `2/total:2`.
    const name = path.slice(path.indexOf('/') + 1).replace(/:\d+$/, '')
    const window = element('button', 'to-window', '↗')
    window.title = 'Open in a window'
    window.onclick = () =>
      box.dispatchEvent(new CustomEvent('db-open', { bubbles: true, detail: { kind: 'data', type: 'SmartView', label: name, inputs: { items: `${view.output}/variables/${path}` } } }))
    box.append(body, window)
    const stops: (() => void)[] = []
    // The host gives the value of the variable as it gives an item in the output of a data view.
    const views = at(view.addresses.views, path, 'views')
    dataView(body, { ...ws, subscribe: (address, f) => (stops.push(ws.subscribe(address, f)), stops.at(-1)!) }, { ...view, output: at(view.output, 'shown'), addresses: { views } }, [{ id: path, label: name }], shown => {
      const text = shown?.line ?? null
      const drawing = shown?.sketch
      line.hidden = text === null && !drawing
      box.hidden = !line.hidden
      if (line.hidden) return
      line.replaceChildren(...(several ? [element('span', 'line-name', `${name} = `)] : []), drawing ? sketch(drawing) : text!)
      line.classList.toggle('failed', shown!.failed)
      line.title = shown!.failed ? '' : drawing ? `${shown!.type}. Click to show it below the line` : `${shown!.type}. Click to choose a data view`
      // With a data view of its own, the value stands below the line, and `Automatic` in the list of data views brings it back.
      line.onclick = shown!.failed ? null : () => (drawing ? ws.write(at(views, shown!.type), { type: shown!.view }) : pickView(ws, views, shown!))
    })
    const added = { line, box, stops }
    opened.set(path, added)
    return added
  }
  const draw = () => {
    // After another edit of the code, the part at this place can be another one.
    for (const [path, { type, name }] of parts) {
      const now = place(path)?.part
      if (!now || now.type !== type || now.name !== name || !drawable(now)) parts.delete(path)
    }
    const open = (path: string) => path in views || parts.has(path)
    for (const [path, { stops }] of opened) {
      if (open(path)) continue
      for (const stop of stops) stop()
      opened.delete(path)
    }
    // The views keep the keyboard, and the code its place, while their elements move.
    const [focused, top, left] = [document.activeElement as HTMLElement | null, body.scrollTop, body.scrollLeft]
    show(body, pieces, open, inside, script?.error)
    body.scrollTo(left, top)
    if (focused && focused !== document.activeElement && body.contains(focused)) focused.focus({ preventScroll: true })
    // A part on several lines has a mark on each, and its sample after the last one.
    const last = new Map([...body.querySelectorAll<HTMLElement>('.part')].map(mark => [mark.dataset.path!, mark]))
    for (const [path, mark] of last) showSample(mark, place(path)!.part.sample)
  }
  body.onclick = event => {
    const path = (event.target as HTMLElement).closest<HTMLElement>('.variable, .part')?.dataset.path
    // The end of a drag that selects text is no click on the variable.
    if (!path || !getSelection()?.isCollapsed) return
    if (path.startsWith('=')) {
      const { part } = place(path)!
      if (part.click !== null) return send(path, { new: part.click, trial: false })
      if (!parts.delete(path)) {
        parts.set(path, part)
        // The host prepares the function for other values while the user reaches for the view.
        send(path, { state: part.state, trial: true })
      }
      return draw()
    }
    if (followed.startsWith('files/') && !script && !view.follows.items && !(path in views)) el.dispatchEvent(new CustomEvent('db-take-items', { bubbles: true }))
    ws.write(at(view.addresses.views, path), path in views ? null : { type: 'DataBrowserCore.SmartView', views: {} })
  }
  // A mod for the view of a part loaded or went away: draw these parts again.
  const redraw = ({ detail: kind }: CustomEvent<string>) => {
    if (!pieces.some(piece => piece.parts.some(part => part.kind === kind))) return
    for (const path of parts.keys()) {
      if (place(path)?.part.kind !== kind) continue
      if (renderers.has(kind)) opened.get(path)?.again?.()
    }
    draw()
  }
  window.addEventListener(RENDERER_CHANGED, redraw as EventListener)
  // The output gets a new revision after each change that could change the code, and mostly the code stays the same.
  // Drawing it again would lose what the user selected in it.
  let drawn = ''
  ws.subscribe(view.output, async () => {
    try {
      const [found, stored] = await Promise.all([output(ws, view.output, {}), ws.read(view.addresses.views).then(whole)])
      const next = JSON.stringify([found.pieces, found.script, Object.keys(stored)])
      if (next === drawn) return
      // The answer to a change says which version the file got from it.
      await answered
      drawn = next
      // The places and the open views belong to one version of the code.
      if (!(found.pieces as Piece[]).every(({ file, version }, i) => pieces[i]?.file === file && (pieces[i].version === version || ownVersions.has(version)))) {
        for (const path of parts.keys()) {
          for (const stop of opened.get(path)?.stops ?? []) stop()
          opened.delete(path)
        }
        waiting.clear()
      }
      pieces = found.pieces
      script = found.script
      arrived()
      views = stored
      if (pieces.length) draw()
      else
        say(
          followed
            ? 'No code of the project makes what this view shows now. A plot of the project shows its code once you select an item that it draws.'
            : 'Drag the wire in the title bar to a window to show the code of its view, or choose a file.',
        )
    } catch (error: any) {
      drawn = ''
      say(String(error.message ?? error))
    }
  })
  return () => {
    window.removeEventListener(RENDERER_CHANGED, redraw as EventListener)
    for (const { stops } of opened.values()) for (const stop of stops) stop()
  }
})
