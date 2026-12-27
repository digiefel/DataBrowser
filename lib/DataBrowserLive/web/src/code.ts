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
//        ┌─────────────────────────────┐         text of the line under `shown.line` and the drawing
//        │ smooth   DataFrame  900 × 2 │
//        │ …                           │
//        └─────────────────────────────┘
//
// A click on a value at the end of a line chooses a data view for it, which then shows it below.
//
// A constant, such as the `9` in `width = 9`, gets a line under it when the pointer is over its line of code. A click on it opens
// the control for its kind (see controls.ts), which changes it in the file. The control of a number or a text takes the place of the
// constant in the line, and any other floats below it, over the code. One is open at a time, until a click elsewhere in the code or Escape:
//
//     14   width = [12]▴▾ ───●──   the slider moves ──▶ write `file/<path>` {first, last, old: '9', new: '12', trial: true}
//                                                       the plot draws with 12, and the file still has 9
//
//                                  the user lets go ──▶ the same write without `trial`: the file has 12
//
// The wire in the title bar chooses the view whose code to show, and the button above the code chooses a file of
// the project.
//
// TODO: typing in the code, with completions from the host. The host
// already saves a text that a client writes to the address of the file, `file/<path>`.

import { control, inLine, sampleOf } from './controls'
import type { Choice, Constant } from './controls'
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
type Piece = { file: string; line: number; start: number; text: string; variables: [number, number, string][]; colors: [number, number, string][]; constants: Constant[] }

// A constant has a path too, so that it can be open as a variable is: `=0.3` is the fourth constant of the first piece.
const constantPath = (piece: number, constant: number) => `=${piece}.${constant}`

// The lines of `piece`, the `number`th, as groups that each end after a line with an open variable, or at the last line: the
// number of the first line, counted from 0, the code, and the open paths of the last line. The code has a `span` for each
// colored part, whose class is the kind, and for each variable and constant, with its path.
function groups({ text, colors, variables, constants }: Piece, number: number, open: (path: string) => boolean) {
  // The host counts characters as Julia does. A character such as 𝑥 takes two places in a JavaScript string.
  const characters = [...text]
  if (characters.at(-1) === '\n') characters.pop()
  // Characters of a name have no color of their own. A constant such as `(:gray, 0.5)` has colored parts, which it replaces.
  const marks = [
    ...constants.map(({ first, last, kind }, i) => ({ first, last, className: `constant ${kind}`, path: constantPath(number, i) })),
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
// elements that `inside` gives for each open variable: one at the end of its line and one below it. `several` tells whether the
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
  let pieces: Piece[] = []
  // The constant whose control is open: its path, the constant as it was when the user opened it, the control, and where a refusal
  // of the host shows.
  let tuned: { path: string; constant: Constant; control: HTMLElement; box: HTMLElement } | undefined
  const place = (path: string) => {
    const [piece, constant] = path.slice(1).split('.').map(Number)
    const found = pieces[piece]?.constants[constant]
    return found && { piece: pieces[piece], constant: found, text: [...pieces[piece].text].slice(found.first - 1, found.last).join('') }
  }
  // The lists of values, each read once.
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
      const box = tuned?.path === path ? tuned.box : undefined
      box?.querySelector('.refused')?.remove()
      if (refused) box?.append(element('span', 'refused', refused))
      else if (next) await next
    }
    sending = false
  }
  const marksOf = (path: string) => body.querySelectorAll<HTMLElement>(`.constant[data-path="${path}"]`)
  // Show `sample` before the constant `mark`: a color as a small square, and a choice as in its list.
  const showSample = (mark: HTMLElement, kind: string, sample: string) => {
    if (mark.previousElementSibling?.matches('.sample')) mark.previousElementSibling.remove()
    if (!sample) return
    const shown = kind === 'color' ? element('span', 'sample square') : sampleOf(sample)
    if (kind === 'color') shown.style.background = sample
    mark.before(shown)
  }
  // Show `text` as the constant in the code now, before the host has it.
  const change = (path: string, text: string, saves: boolean, sample?: string) => {
    const [first, ...others] = marksOf(path)
    if (first) first.textContent = text
    for (const other of others) other.textContent = ''
    if (first && sample !== undefined) showSample(first, place(path)!.constant.kind, sample)
    send(path, text, saves)
  }
  // Put the open control where its constant is now: in the line, or below it. A control over the code is a popover, which the
  // browser draws above every window, so the edge of this one does not cut it.
  const attach = () => {
    if (!tuned || !el.isConnected) return
    const { path, constant, box } = tuned
    const mark = marksOf(path)[0]
    if (!mark) return
    mark.classList.add('open')
    if (inLine(constant)) {
      mark.hidden = true
      mark.after(box)
      return
    }
    if (!box.isConnected) el.append(box)
    if (!box.matches(':popover-open')) box.showPopover()
    const { left, top, bottom } = mark.getBoundingClientRect()
    const [width, height] = [box.offsetWidth, box.offsetHeight]
    const below = bottom + 4 + height <= innerHeight || top < height + 4
    Object.assign(box.style, { left: `${Math.max(4, Math.min(left, innerWidth - width - 4))}px`, top: `${below ? bottom + 4 : top - 4 - height}px` })
  }
  body.addEventListener('scroll', attach)
  const close = () => {
    if (!tuned) return
    const { path, box } = tuned
    // A field saves what the user typed when it loses the keyboard.
    if (box.contains(document.activeElement)) (document.activeElement as HTMLElement).blur()
    tuned = undefined
    box.remove()
    for (const mark of marksOf(path)) {
      mark.classList.remove('open')
      mark.hidden = false
    }
  }
  const openControl = (path: string, byTouch: boolean) => {
    const { constant, text } = place(path)!
    const box = element(inLine(constant) ? 'span' : 'div', inLine(constant) ? 'in-line' : 'over')
    if (!inLine(constant)) box.popover = 'manual'
    const found = control(constant, text, { try: (text, sample) => change(path, text, false, sample), save: (text, sample) => change(path, text, true, sample) }, choices)
    box.append(found)
    tuned = { path, constant, control: found, box }
    attach()
    // The values of a choice and the names of the colors arrive later, and change the size of the control.
    if (!inLine(constant)) choices(constant.kind === 'color' ? 'color' : constant.name).then(attach)
    // On a phone the focus would open the keyboard over the slider.
    const field = found.querySelector<HTMLInputElement>('.field')
    if (field && inLine(constant) && !byTouch) {
      field.focus({ preventScroll: true })
      field.select()
    }
    // The host prepares the function for other values while the user reaches for the control.
    send(path, text, false)
  }
  // The constant whose control the press of this click closed, so that a click on an open constant closes it.
  let closed = ''
  el.addEventListener('pointerdown', event => {
    if (tuned && !tuned.box.contains(event.target as Node)) {
      closed = tuned.path
      close()
    } else closed = ''
  })
  el.addEventListener('keydown', event => {
    if (event.key !== 'Escape' || !tuned) return
    event.stopPropagation()
    close()
  })
  const inside = (path: string, several: boolean) => {
    const before = opened.get(path)
    if (before) return before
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
    const now = tuned && place(tuned.path)?.constant
    if (tuned && (now?.kind !== tuned.constant.kind || now.name !== tuned.constant.name)) close()
    const open = (path: string) => path in views
    for (const [path, { stops }] of opened) {
      if (open(path)) continue
      for (const stop of stops) stop()
      opened.delete(path)
    }
    // The controls keep the keyboard, and the code its place, while their elements move.
    const [focused, top, left] = [document.activeElement as HTMLElement | null, body.scrollTop, body.scrollLeft]
    show(body, pieces, open, inside)
    attach()
    body.scrollTo(left, top)
    if (focused && focused !== document.activeElement && body.contains(focused)) focused.focus({ preventScroll: true })
    for (const mark of body.querySelectorAll<HTMLElement>('.constant:is(.color, .choice)')) {
      const { constant, text } = place(mark.dataset.path!)!
      // The value of a color is the color as `#dc143c`.
      if (constant.kind === 'color') showSample(mark, 'color', constant.value)
      else choices(constant.name).then(all => mark.textContent === text && showSample(mark, 'choice', all.find(choice => choice.text === text)?.sample ?? ''))
    }
  }
  body.onclick = event => {
    const target = event.target as HTMLElement
    const mark = target.closest('.sample')?.nextElementSibling ?? target.closest('.variable, .constant')
    const path = (mark as HTMLElement | null)?.dataset.path
    // The end of a drag that selects text is no click on the variable.
    if (!path || !getSelection()?.isCollapsed) return
    if (path.startsWith('=')) {
      const { constant, text } = place(path)!
      if (constant.kind === 'switch') return change(path, text === 'true' ? 'false' : 'true', true)
      if (closed !== path) openControl(path, (event as PointerEvent).pointerType === 'touch')
      return
    }
    rt.write(at(view.addresses.views, path), path in views ? null : { type: 'DataBrowserCore.Workspace.SmartView', views: {} })
  }
  // The output gets a new revision after each change that could change the code, and mostly the code stays the same.
  // Drawing it again would lose what the user selected in it.
  let drawn = ''
  rt.subscribe(view.output, async () => {
    try {
      const [found, stored] = await Promise.all([output(rt, view.output, {}), rt.read(view.addresses.views).then(whole)])
      const next = JSON.stringify([found.pieces, Object.keys(stored)])
      if (next === drawn) return
      drawn = next
      pieces = found.pieces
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
})
