// The declaration is in Julia: kind :plot, input items, state plot, plots and url.
// The Julia host draws the figure with WGLMakie in a web page of its own, and the state `url`
// holds the address of that page. This renderer shows the page, under the label of the plot that
// the page draws. The state `plots` holds the labels of the plots that fit the items, and the
// command `plot.choose` writes the one that the user picks among them to the state `plot`.
// TODO: draw the figure with WgpuMakie, from values that arrive through the runtime interface.

import { commands } from './commands'
import { pick } from './picker'
import { renderer } from './renderer'
import { whole } from './runtime'

// For each plot on screen, the function that opens the picker of its plots.
const choosers = new WeakMap<Element, () => void>()

// Choose the plot of the focused window among the plots that fit its items.
commands.set('plot.choose', {
  title: 'Choose plot',
  run: () => choosers.get(document.querySelector('db-window.focused .plot')!)?.(),
})

export default renderer('plot', (el, rt, view) => {
  const chosen = document.createElement('button')
  const frame = document.createElement('iframe')
  chosen.dataset.command = 'plot.choose'
  el.classList.add('plot')
  el.append(chosen, frame)

  // The page draws the plot of the state `plot`, or the first plot that fits while the state is empty.
  let plots: string[] = []
  let plot = ''
  const label = () => (chosen.textContent = (plot ? plots.find(value => value === plot) : plots[0]) ?? 'No plot')
  rt.subscribe(view.state.plots, async () => {
    plots = [...(whole(await rt.read(view.state.plots)) ?? [])].map(String)
    label()
  })
  rt.subscribe(view.state.plot, async () => {
    plot = String(whole(await rt.read(view.state.plot)) ?? '')
    label()
  })
  choosers.set(el, () =>
    pick('Plot', plots.map(value => ({ label: value, value })), value => rt.write(view.state.plot, value)),
  )

  // The state is empty until the host serves the page.
  let shown = ''
  rt.subscribe(view.state.url, async () => {
    const url = String(whole(await rt.read(view.state.url)) ?? '')
    if (url !== shown) frame.src = shown = url
  })
})
