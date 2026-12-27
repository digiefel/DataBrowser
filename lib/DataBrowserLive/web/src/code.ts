// The declaration is in Julia: kind :code, input code. The input follows the address of the code: that
// of another view, `view/<view id>/code`, or a file of the project, such as `file/plots/plot.jl`. The output of
// the view has the field `pieces`, a list of pieces of code, each with its file, the line where it starts, its text, its
// variables, and what each part of the text is, such as a keyword or a string, which the host reads with Julia's own parser:
//
//     view/<view id>/output ──▶ show ──▶ the place of each piece, then line numbers and code
//
// The variables whose value the host can give are underlined. A click on one shows its value, and
// another click hides it. The state `views` says which variables are open, so every window of the view opens the
// same ones. A value that fits in one line stands at the end of the line of its variable, also a list or a matrix of numbers, as a small
// drawing of it. Any other stands below the line:
//
//     12   total = sum(data)   48.2           click ──▶ view/<view id>/state/views/2%2Ftotal = a SmartView
//          ─────                                                │
//     13   smooth = DataFrame(…)                                ▼
//          ──────                                view/<view id>/output/shown/2%2Ftotal, whose reply has the
//        ┌─────────────────────────────┐         text of the line under `shown.line`, or null
//        │ smooth   DataFrame  900 × 2 │
//        │ …                           │
//        └─────────────────────────────┘
//
// A click on a value at the end of a line chooses a data view for it, which then shows it below.
//
// A constant that a click can change, such as the `9` in `width = 9`, has a gray background. A color and a choice, such as `:dash`,
// have a sample after them, on the same background. A click on a constant opens
// its widget below the line (see widgets.ts), which changes it in the file. Each window of the view opens its own widgets:
//
//     14   width = 12              the slider moves ──▶ write `file/<path>` {first, last, old: '9', new: '12', trial: true}
//                                                       the plot draws with 12, and the file still has 9
//        0 ─────●────── 18
//                                  the user lets go ──▶ the same write without `trial`: the file has 12
//
// The wire in the title bar chooses the view whose code to show, and the button above the code chooses a file of
// the project.
//
// TODO: typing in the code, with completions from the host. The host
// already saves a text that a client writes to the address of the file, `file/<path>`.

import { sampleFor, sampleOf, widget, widgets, WIDGETS_CHANGED } from './widgets'
import type { Choice, Place } from './widgets'
import { dataView, element, pickView } from './data'
import { sketch } from './sketch'
import { pick } from './picker'
import { renderer } from './renderer'
import { at, output, whole } from './runtime'
import type { Runtime } from './runtime'

// The files that hold code or other text to read. A project can also hold its data, whose files this leaves out.
const TEXT = /\.(jl|toml|js|mjs|ts|html|css|md|typ|py|sql|json|txt)$/i

// List the files and folders in `folder`, such as `plots/`, and call `chosen` with the path of the file that the user
// picks. A picked folder lists its own files. The host lists one folder at a time, since a folder of data can be very large.
async function choose(rt: Runtime, folder: string, chosen: (file: string) => void) {
  const names: string[] = whole(await rt.read(`file/${folder}`))
  const above = folder && [{ label: '../', value: folder.replace(/[^/]+\/$/, '') }]
  const listed = names.filter(name => name.endsWith('/') || TEXT.test(name)).map(name => ({ label: name, value: folder + name }))
  pick(folder ? `File in ${folder}` : 'File of the project', [...listed, ...(above || [])], path => {
    if (!path || path.endsWith('/')) choose(rt, path, chosen)
    else chosen(path)
  })
}

// `colors` holds, for each colored part of `text`, its first and last character, counted from 1, and its kind. `variables`
// holds the place of each variable in the same way, and its path, such as `2/total`. `start` is the place of the text in the file.
type Piece = { file: string; line: number; start: number; text: string; variables: [number, number, string][]; colors: [number, number, string][]; constants: Place[] }

// The constants of `places` that this client can draw. In place of one whose widget it does not have, as before the mod of the widget has loaded,
// it takes the parts.
const drawable = (places: Place[]): Place[] => places.flatMap(place => (widgets.has(place.widget) ? [place] : drawable(place.parts)))

// A constant has a path too, so that it can be open as a variable is: `=0.3` is the fourth constant of the first piece.
const constantPath = (piece: number, constant: number) => `=${piece}.${constant}`

// The lines of `piece`, the `number`th, as groups that each end after a line with an open variable or constant, or at the last line: the
// number of the first line, counted from 0, the code, and the open paths of the last line. The code has a `span` for each
// colored part, whose class is the kind, and for each variable and constant, with its path.
function groups({ text, colors, variables, constants }: Piece, number: number, open: (path: string) => boolean) {
  // The host counts characters as Julia does. A character such as 𝑥 takes two places in a JavaScript string.
  const characters = [...text]
  if (characters.at(-1) === '\n') characters.pop()
  // Characters of a name have no color of their own. A constant such as `(:gray, 0.5)` has colored parts, which it replaces.
  const marks = [
    ...constants.map(({ first, last, widget }, i) => ({ first, last, className: `constant ${widget}`, path: constantPath(number, i) })),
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
      if (group.open.length) {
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

// Show `pieces` in `el`, each below its place, with the number of each line in its file beside it, and with the two
// elements that `inside` gives for each open variable or constant: one at the end of its line and one below it. `several` tells whether the
// line has more variables.
function show(el: HTMLElement, pieces: Piece[], open: (path: string) => boolean, inside: (path: string, several: boolean) => { line: HTMLElement; box: HTMLElement }) {
  el.replaceChildren(
    ...pieces.map((piece, number) => {
      const { file, line } = piece
      const section = document.createElement('section')
      section.append(element('div', 'place', file ? (line > 1 ? `${file}:${line}` : file) : 'In no file yet'))
      const { groups: found, lines } = groups(piece, number, open)
      found.forEach(({ first, code, open }, i) => {
        const count = (found[i + 1]?.first ?? lines) - first
        // A line with several variables says which one each value belongs to.
        const several = piece.variables.filter(variable => lineOf(piece, variable) === first + count - 1).length > 1
        const values = open.map(path => inside(path, several))
        code.append(...values.map(value => value.line))
        section.append(element('pre', 'numbers', Array.from({ length: count }, (_, n) => n + first + Number(line)).join('\n')), code, ...values.map(value => value.box))
      })
      return section
    }),
  )
}

export default renderer('code', (el, rt, view) => {
  el.classList.add('code')
  const followed = view.follows.code ?? ''
  const file = document.createElement('button')
  const body = document.createElement('div')
  file.className = 'choose'
  file.title = 'Choose the file'
  file.textContent = followed.startsWith('file/') ? followed.slice('file/'.length) : 'Choose a file'
  el.append(file, body)
  const say = (text: string) => {
    const note = document.createElement('p')
    note.textContent = text
    body.replaceChildren(note)
  }
  file.onclick = () =>
    choose(rt, '', path => rt.write(`view/${view.id}/input/code`, `file/${path}`)).catch(error => say(error.message))
  // Each open variable, by its path: its value at the end of the line and below it, one of them hidden, and the end of the subscriptions of that value.
  const opened = new Map<string, { line: HTMLElement; box: HTMLElement; stops: (() => void)[] }>()
  let views: Record<string, unknown> = {}
  // The pieces as the host gives them, and with only the constants that this client can draw.
  let given: Piece[] = []
  let pieces: Piece[] = []
  // Each constant with an open widget, by its path: the constant as it was when the user opened it.
  const constants = new Map<string, Place>()
  const place = (path: string) => {
    const [piece, constant] = path.slice(1).split('.').map(Number)
    const found = pieces[piece]?.constants[constant]
    return found && { piece: pieces[piece], constant: found, text: [...pieces[piece].text].slice(found.first - 1, found.last).join('') }
  }
  // The lists of symbols, each read once.
  const lists = new Map<string, Promise<Choice[]>>()
  const choices = (name: string) => {
    if (!lists.has(name)) lists.set(name, rt.read(`${view.output}/choices/${name}`).then(reply => (reply.kind === 'table' ? reply.table.toArray().map(row => ({ text: String(row.text), sample: String(row.sample) })) : [])))
    return lists.get(name)!
  }
  // The values that wait for the host, by the path of the constant. While the host handles one, a newer one replaces the one that waits,
  // so a fast drag skips values and never falls behind.
  const waiting = new Map<string, { text: string; saves: boolean }>()
  let sending = false
  // Called when the code of the view arrives again, as after a save.
  let arrived = () => {}
  const send = async (path: string, text: string, saves: boolean) => {
    // A value to save keeps its mark when the user moves on before it was sent.
    waiting.set(path, { text, saves: saves || !!waiting.get(path)?.saves })
    if (sending) return
    sending = true
    for (const [path, { text, saves }] of waiting) {
      waiting.delete(path)
      const at = place(path)
      if (!at) continue
      const { piece, constant } = at
      // The places in the text are other ones after a save, so the next write waits for the new code.
      const next = saves && text !== at.text && new Promise<void>(done => ((arrived = done), setTimeout(done, 5000)))
      const refused = await rt.write(`file/${piece.file}`, { first: piece.start + constant.first - 1, last: piece.start + constant.last - 1, old: at.text, new: text, trial: !saves })
      const box = opened.get(path)?.box
      box?.querySelector('.refused')?.remove()
      if (refused) box?.append(element('p', 'refused', refused))
      else if (next) await next
    }
    sending = false
  }
  // Show `sample` after the text of the constant `mark`: a color as a small square, and a choice as in its list.
  const showSample = (mark: HTMLElement, sample: string) => {
    mark.querySelector('.sample')?.remove()
    if (!sample) return
    const shown = mark.matches('.color') ? element('span', 'sample square') : sampleOf(sample)
    if (mark.matches('.color')) shown.style.background = sample
    mark.append(shown)
  }
  // Show `text` as the constant in the code now, before the host has it, with its sample if it has one.
  const change = (path: string, text: string, saves: boolean, sample = '') => {
    const [first, ...others] = body.querySelectorAll<HTMLElement>(`.constant[data-path="${path}"]`)
    if (first) {
      first.textContent = text
      showSample(first, sample)
    }
    for (const other of others) other.replaceChildren()
    send(path, text, saves)
  }
  const insideConstant = (path: string) => {
    const { constant, text } = place(path)!
    const box = element('div', 'inside')
    box.append(widget(constant, text, choices, (text, saves, sample) => change(path, text, saves, sample)))
    const added = { line: element('span', ''), box, stops: [] }
    opened.set(path, added)
    return added
  }
  const inside = (path: string, several: boolean) => {
    const before = opened.get(path)
    if (before) return before
    if (path.startsWith('=')) return insideConstant(path)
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
    dataView(body, { ...rt, subscribe: (address, f) => (stops.push(rt.subscribe(address, f)), stops.at(-1)!) }, { ...view, output: at(view.output, 'shown'), outputs: {}, addresses: { views } }, [{ id: path, label: name }], shown => {
      const text = shown?.line ?? null
      const drawing = shown?.sketch
      line.hidden = text === null && !drawing
      box.hidden = !line.hidden
      if (line.hidden) return
      line.replaceChildren(...(several ? [element('span', 'line-name', `${name} = `)] : []), drawing ? sketch(drawing) : text!)
      line.classList.toggle('failed', shown!.failed)
      line.title = shown!.failed ? '' : drawing ? `${shown!.type}. Click to show it below the line` : `${shown!.type}. Click to choose a data view`
      // With a data view of its own, the value stands below the line, and `Automatic` in the list of data views brings it back.
      line.onclick = shown!.failed ? null : () => (drawing ? rt.write(at(views, shown!.type), { type: shown!.view }) : pickView(rt, views, shown!))
    })
    const added = { line, box, stops }
    opened.set(path, added)
    return added
  }
  const draw = () => {
    // After another edit of the code, the constant at this place can be another one.
    for (const [path, { widget, name }] of constants) {
      const now = place(path)?.constant
      if (now?.widget !== widget || now.name !== name) constants.delete(path)
    }
    const open = (path: string) => path in views || constants.has(path)
    for (const [path, { stops }] of opened) {
      if (open(path)) continue
      for (const stop of stops) stop()
      opened.delete(path)
    }
    // The widgets keep the keyboard, and the code its place, while their elements move.
    const [focused, top, left] = [document.activeElement as HTMLElement | null, body.scrollTop, body.scrollLeft]
    show(body, pieces, open, inside)
    body.scrollTo(left, top)
    if (focused && focused !== document.activeElement && body.contains(focused)) focused.focus({ preventScroll: true })
    // A constant on several lines has a mark on each, and its sample after the last one.
    const last = new Map([...body.querySelectorAll<HTMLElement>('.constant:is(.color, .choice)')].map(mark => [mark.dataset.path!, mark]))
    for (const [path, mark] of last) showSample(mark, sampleFor(place(path)!.constant))
  }
  body.onclick = event => {
    const path = (event.target as HTMLElement).closest<HTMLElement>('.variable, .constant')?.dataset.path
    // The end of a drag that selects text is no click on the variable.
    if (!path || !getSelection()?.isCollapsed) return
    if (path.startsWith('=')) {
      const { constant, text } = place(path)!
      if (constant.widget === 'switch') return change(path, text === 'true' ? 'false' : 'true', true)
      if (!constants.delete(path)) {
        constants.set(path, constant)
        // The host prepares the function for other values while the user reaches for the widget.
        send(path, text, false)
      }
      return draw()
    }
    rt.write(at(view.addresses.views, path), path in views ? null : { type: 'DataBrowserCore.Workspace.SmartView', views: {} })
  }
  // A mod with a widget loaded or went away: draw its constants again.
  const redraw = () => {
    pieces = given.map(piece => ({ ...piece, constants: drawable(piece.constants) }))
    for (const path of constants.keys()) opened.delete(path)
    if (pieces.length) draw()
  }
  window.addEventListener(WIDGETS_CHANGED, redraw)
  // The output gets a new revision after each change that could change the code, and mostly the code stays the same.
  // Drawing it again would lose what the user selected in it.
  let drawn = ''
  rt.subscribe(view.output, async () => {
    try {
      const [found, stored] = await Promise.all([output(rt, view.output, {}), rt.read(view.addresses.views).then(whole)])
      const next = JSON.stringify([found.pieces, Object.keys(stored)])
      if (next === drawn) return
      drawn = next
      given = found.pieces
      pieces = given.map(piece => ({ ...piece, constants: drawable(piece.constants) }))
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
  return () => window.removeEventListener(WIDGETS_CHANGED, redraw)
})
