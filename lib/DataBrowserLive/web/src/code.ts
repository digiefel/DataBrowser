// The declaration is in Julia: kind :code, input code. The input follows the address of the code: that
// of another view, `view/<view id>/code`, or a file of the project, such as `file/plots/plot.jl`. The output of
// the view is a list of pieces of code, each with its file, the line where it starts and its text:
//
//     view/<view id>/output ──▶ show ──▶ the place of each piece, then line numbers and code
//
// The wire in the title bar chooses the view whose code to show, and the button above the code chooses a file of
// the project.
//
// TODO: editing the code, with highlighting and the completions of the language server. The host
// already saves a text that a client writes to the address of the file, `file/<path>`.

import { pick } from './picker'
import { renderer } from './renderer'
import { output, whole } from './runtime'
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

type Piece = { file: string; line: number; text: string }

// Show `pieces` in `el`, each below its place, with the number of each line in its file beside it.
function show(el: HTMLElement, pieces: Piece[]) {
  el.replaceChildren(
    ...pieces.map(({ file, line, text }) => {
      const place = document.createElement('div')
      place.className = 'place'
      place.textContent = file ? (line > 1 ? `${file}:${line}` : file) : 'In no file yet'
      const lines = text.split('\n')
      if (lines.length > 1 && lines.at(-1) === '') lines.pop()
      const numbers = document.createElement('pre')
      numbers.className = 'numbers'
      numbers.textContent = lines.map((_, i) => i + Number(line)).join('\n')
      const code = document.createElement('pre')
      code.textContent = lines.join('\n')
      const piece = document.createElement('section')
      piece.append(place, numbers, code)
      return piece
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
  // The output gets a new revision after each change that could change the code, and mostly the code stays the same.
  // Drawing it again would lose what the user selected in it.
  let drawn = ''
  rt.subscribe(view.output, async () => {
    try {
      const pieces: Piece[] = await output(rt, view.output, {})
      const found = JSON.stringify(pieces)
      if (found === drawn) return
      drawn = found
      if (pieces.length) show(body, pieces)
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
