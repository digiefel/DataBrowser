// The declaration is in Julia: kind :code, input code. The input follows the address of the code: that
// of another view, `view/<view id>/code`, or a file of the project, such as `file/plots/plot.jl`. The output of
// the view is a list of pieces of code, each with its file, the line where it starts, its text, and what each part of the text
// is, such as a keyword or a string, which the host reads with Julia's own parser:
//
//     view/<view id>/output ──▶ show ──▶ the place of each piece, then line numbers and code
//
// The variables whose value the host can give are underlined. A click on one shows its value below the line, and
// another click hides it. The state `views` says which variables are open, so every window of the view opens the
// same ones:
//
//     12   total = sum(data)          click ──▶ view/<view id>/state/views/2%2Ftotal = a SmartView
//          ─────                                        │
//        ┌──────────────────────┐                       ▼
//        │ total   Float64      │     ◀── view/<view id>/output/shown/2%2Ftotal
//        │ 48.2                 │
//        └──────────────────────┘
//     13   half = total / 2
//
// The wire in the title bar chooses the view whose code to show, and the button above the code chooses a file of
// the project.
//
// TODO: editing the code, with completions from the host. The host
// already saves a text that a client writes to the address of the file, `file/<path>`.

import { dataView, element } from './data'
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
// holds the place of each variable in the same way, and its path, such as `2/total`.
type Piece = { file: string; line: number; text: string; variables: [number, number, string][]; colors: [number, number, string][] }

// The lines of `piece`, as groups that each end after a line with an open variable, or at the last line: the
// number of the first line, counted from 0, the code, and the open variables of the last line. The code has a `span` for each
// colored part, whose class is the kind, and for each variable, with its path.
function groups({ text, colors, variables }: Piece, open: (path: string) => boolean) {
  // The host counts characters as Julia does. A character such as 𝑥 takes two places in a JavaScript string.
  const characters = [...text]
  if (characters.at(-1) === '\n') characters.pop()
  // Characters of a name have no color of their own, so the marks do not overlap.
  const marks = [...colors.map(mark => ({ mark, path: '' })), ...variables.map(mark => ({ mark, path: mark[2] }))].sort((a, b) => a.mark[0] - b.mark[0])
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
  for (const { mark: [first, last, kind], path } of marks) {
    if (first <= end) continue
    add(end, first - 1)
    if (path && open(path)) group.open.push(path)
    add(first - 1, last, path ? `variable${open(path) ? ' open' : ''}` : kind, path)
    end = last
  }
  add(end, characters.length)
  return { groups: [...found, group], lines: line + 1 }
}

// Show `pieces` in `el`, each below its place, with the number of each line in its file beside it, and below a line the
// element that `inside` gives for each of its open variables.
function show(el: HTMLElement, pieces: Piece[], open: (path: string) => boolean, inside: (path: string) => HTMLElement) {
  el.replaceChildren(
    ...pieces.map(piece => {
      const { file, line } = piece
      const section = document.createElement('section')
      section.append(element('div', 'place', file ? (line > 1 ? `${file}:${line}` : file) : 'In no file yet'))
      const { groups: found, lines } = groups(piece, open)
      found.forEach(({ first, code, open }, i) => {
        const count = (found[i + 1]?.first ?? lines) - first
        section.append(element('pre', 'numbers', Array.from({ length: count }, (_, n) => n + first + Number(line)).join('\n')), code, ...open.map(inside))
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
  // Each open variable, by its path: the element with its value, and the end of the subscriptions of that value.
  const opened = new Map<string, { box: HTMLElement; stops: (() => void)[] }>()
  let views: Record<string, unknown> = {}
  let pieces: Piece[] = []
  const inside = (path: string) => {
    const before = opened.get(path)
    if (before) return before.box
    const box = element('div', 'inside')
    const body = document.createElement('div')
    const name = path.slice(path.indexOf('/') + 1)
    const window = element('button', 'to-window', '↗')
    window.title = 'Open in a window'
    window.onclick = () =>
      box.dispatchEvent(new CustomEvent('db-open', { bubbles: true, detail: { kind: 'data', type: 'SmartView', label: name, inputs: { items: `${view.output}/variables/${path}` } } }))
    box.append(body, window)
    const stops: (() => void)[] = []
    // The host gives the value of the variable as it gives an item in the output of a data view.
    const views = at(view.addresses.views, path, 'views')
    dataView(body, { ...rt, subscribe: (address, f) => (stops.push(rt.subscribe(address, f)), stops.at(-1)!) }, { ...view, output: at(view.output, 'shown'), outputs: {}, addresses: { views } }, [{ id: path, label: name }])
    opened.set(path, { box, stops })
    return box
  }
  const draw = () => {
    for (const [path, { stops }] of opened) {
      if (path in views) continue
      for (const stop of stops) stop()
      opened.delete(path)
    }
    show(body, pieces, path => path in views, inside)
  }
  body.onclick = event => {
    const path = (event.target as HTMLElement).closest<HTMLElement>('.variable')?.dataset.path
    // The end of a drag that selects text is no click on the variable.
    if (!path || !getSelection()?.isCollapsed) return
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
