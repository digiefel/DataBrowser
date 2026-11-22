// The declaration is in Julia: kind :plot, input items, state plot and url.
// The Julia host draws the figure with WGLMakie in a web page of its own, and the state `url`
// holds the address of that page. This renderer shows the page.
// TODO: draw the figure here, from values that arrive through the runtime interface.

import { renderer } from './renderer'

export default renderer('plot', (el, rt, view) => {
  const frame = document.createElement('iframe')
  el.classList.add('plot')
  el.append(frame)

  // The state is empty until the host serves the page.
  let shown = ''
  rt.subscribe(view.state.url, async () => {
    const batch = await rt.scan(view.state.url)
    const url = String(batch.table.getChildAt(0)?.get(0) ?? '')
    if (url !== shown) frame.src = shown = url
  })
})
