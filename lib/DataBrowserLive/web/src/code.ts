// The declaration is in Julia: kind :code, state file. The state `file` holds the path of a file
// from the folder of `databrowser.toml`, such as `plots/plot.jl`, and the output of the view is the
// text of that file, which gets a new revision each time the file changes:
//
//     view/<id>/output ──▶ show ──▶ line numbers and code
//
// TODO: editing the code, with highlighting and the completions of the language server. The host
// already saves a text that a client writes to the address of the file, `file/<path>`.

import { renderer } from './renderer'
import { output } from './runtime'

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
  rt.subscribe(view.output, async () => {
    try {
      const text = await output(rt, view.output, {})
      show(el, typeof text === 'string' ? text : '')
    } catch (error: any) {
      el.textContent = String(error.message ?? error)
    }
  })
})
