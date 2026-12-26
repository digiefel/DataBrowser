// The declaration is in Julia: kind :code, state file. The state `file` holds the path of a file
// from the folder of `databrowser.toml`, such as `plots/plot.jl`, and the output of the view is the
// text of that file, which gets a new revision each time the file changes:
//
//     view/<view id>/output ──▶ show ──▶ line numbers and code
//
// The button above the code shows the path of the file, and lists the files of the project to choose another one.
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

// Show `text` in `el`, with the number of each line beside it.
function show(el: HTMLElement, text: string) {
  const lines = text.split('\n')
  if (lines.length > 1 && lines.at(-1) === '') lines.pop()
  const numbers = document.createElement('pre')
  numbers.className = 'numbers'
  numbers.textContent = lines.map((_, i) => i + 1).join('\n')
  const code = document.createElement('pre')
  code.textContent = lines.join('\n')
  el.replaceChildren(numbers, code)
}

export default renderer('code', (el, rt, view) => {
  el.classList.add('code')
  const file = document.createElement('button')
  const body = document.createElement('div')
  file.className = 'choose'
  file.title = 'Choose the file'
  file.textContent = 'Choose a file'
  el.append(file, body)
  view.follow(['file'], () => (file.textContent = view.state.file || 'Choose a file'))
  file.onclick = () => choose(rt, '', path => view.write({ file: path })).catch(error => (body.textContent = error.message))
  rt.subscribe(view.output, async () => {
    try {
      const text = await output(rt, view.output, {})
      show(body, typeof text === 'string' ? text : '')
    } catch (error: any) {
      body.textContent = String(error.message ?? error)
    }
  })
})
