// The declaration is in Julia: kind :code, state file. The state `file` holds the path of a file
// from the folder of `databrowser.toml`, such as `plots/plot.jl`, and the view shows the code of
// that file, from the address `file/plots/plot.jl`, again each time the file changes:
//
//     file/<path> ──▶ show ──▶ line numbers and code
//
// TODO: editing the code, with highlighting and the completions of the language server. The host
// already saves a text that a client writes to the address `file/<path>`.

import { renderer } from './renderer'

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
  // The address of the file that the view shows, and the end of its subscription.
  let address = ''
  let stop = () => {}
  rt.subscribe(view.state.file, async () => {
    const reply = await rt.read(view.state.file)
    const file = reply.kind === 'text' ? reply.text : ''
    if (`file/${file}` === address) return
    stop()
    address = `file/${file}`
    if (!file) {
      stop = () => {}
      return void (el.textContent = 'No file')
    }
    const shown = address
    stop = rt.subscribe(shown, async () => {
      try {
        const reply = await rt.read(shown)
        if (shown === address && reply.kind === 'text') show(el, reply.text)
      } catch (error: any) {
        if (shown === address) el.textContent = String(error.message ?? error)
      }
    })
  })
})
