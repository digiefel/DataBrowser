// The declarations are in Julia: kind :makie, input items, state plot, plots and limits; kind
// :grafico, input items, state plot, file and limits. Both views show a Makie figure.
//
// A MakieView shows a plot that the project gives for the type of its items. Its state `plots`
// holds the labels of the plots that fit the items, and the command `plot.choose` writes the one
// that the user picks among them to the state `plot`.
//
// A GraficoView shows a plot made by `@plot`, which the user builds in the plot editor of the
// viewer. Its state `file` holds the path of the file whose code makes the plot, such as
// `plots/grafico1.jl`, and the button with the name of the file opens a code view of that file
// beside the window.
//
// Each window that shows the view is a plot window of the host, with a figure of its own. The
// window follows the output of the view, `view/<id>/output`, under an id of its own, and the host
// makes the messages that draw its figure, which the viewer of WgpuMakie draws:
//
//     read view/<id>/output    ──▶ viewer ──▶ canvas
//     write view/<id>/output   ◀── viewer ◀── mouse: the messages applied, a message of the
//                                                    viewer, or the size of the figure
//
// The toolbar and the editor panel of the viewer take part of the window, and the figure the rest.

import { openViewer } from '../../../WgpuMakie/web/viewer.js'
import { commands } from './commands'
import { pick } from './picker'
import { renderer, type View } from './renderer'
import { whole, type Runtime } from './runtime'

// For each plot on screen, the function that opens the picker of its plots.
const choosers = new WeakMap<Element, () => void>()

// Choose the plot of the focused window among the plots that fit its items.
commands.set('plot.choose', {
  title: 'Choose plot',
  run: () => choosers.get(document.querySelector('db-window.focused .plot')!)?.(),
})

// The button that opens the picker of the plots of a MakieView.
function makie(el: HTMLElement, rt: Runtime, view: View): HTMLElement {
  const chosen = document.createElement('button')
  chosen.className = 'choose'
  chosen.dataset.command = 'plot.choose'
  // The host draws the plot of the state `plot`, or the first plot that fits while the state is empty.
  let plots: string[] = []
  let plot = ''
  const label = () => (chosen.textContent = (plot ? plots.find(value => value === plot) : plots[0]) ?? 'No plot')
  rt.subscribe(view.state.plots, async () => {
    plots = [...(whole(await rt.read(view.state.plots)) ?? [])].map(String)
    label()
  })
  rt.subscribe(view.state.plot, async () => {
    const reply = await rt.read(view.state.plot)
    plot = reply.kind === 'text' ? reply.text : ''
    label()
  })
  choosers.set(el, () =>
    pick(
      'Plot',
      plots.map(value => ({ label: value, value })),
      value => rt.write(view.state.plot, value),
    ),
  )
  return chosen
}

// The button with the name of the file of a GraficoView, which opens the code of the file beside
// the window. A view gets its file at the first edit in the plot editor.
function grafico(el: HTMLElement, rt: Runtime, view: View): HTMLElement {
  const code = document.createElement('button')
  code.title = 'Show the code of the plot'
  let file = ''
  rt.subscribe(view.state.file, async () => {
    const reply = await rt.read(view.state.file)
    file = reply.kind === 'text' ? reply.text : ''
    code.textContent = file.split('/').at(-1)!
    code.hidden = !file
  })
  code.onclick = event => {
    event.stopPropagation()
    el.dispatchEvent(new CustomEvent('db-open', { bubbles: true, detail: { kind: 'code', settings: { file } } }))
  }
  return code
}

renderer('makie', (el, rt, view) => draw(el, rt, view, makie(el, rt, view)))
renderer('grafico', (el, rt, view) => draw(el, rt, view, grafico(el, rt, view)))

// Draw the figure of the view in `el`, below `button` and the status, with a spinner until it shows.
function draw(el: HTMLElement, rt: Runtime, view: View, button: HTMLElement) {
  const status = document.createElement('span')
  const figure = document.createElement('div')
  // A spinner in the middle of the figure while the host draws it and its viewer opens.
  const loading = document.createElement('i')
  loading.className = 'loading'
  loading.title = 'Loading'
  loading.hidden = true
  el.classList.add('plot')
  el.append(button, status, figure, loading)

  const output = `view/${view.id}/output`
  // The id of this window in the host, which keeps a figure for it.
  const window = crypto.randomUUID()
  // The size of the figure: the part of the window that the viewer leaves to it, or the whole window
  // before the first viewer opens.
  let plotted: { width: number; height: number } | undefined
  const size = () => plotted ?? { width: figure.clientWidth, height: figure.clientHeight }
  // The viewer of the figure on screen, the opening of the window in the host and the number of
  // messages before that figure, and the number of messages applied.
  let viewer: Awaited<ReturnType<typeof openViewer>> | undefined
  let opened = -1
  let start = -1
  let applied = 0
  const clear = () => {
    viewer?.close()
    viewer = undefined
    start = -1
  }
  // Creating a viewer takes a while, so each change of the viewer waits for the one before it.
  let last: Promise<unknown> = Promise.resolve()
  const queue = (f: () => unknown) => (last = last.then(f).catch(error => {
    console.error(error)
    status.textContent = String(error.message ?? error)
  }))

  // Show the status, and give the viewer the messages that it lacks. A new figure starts again in
  // the viewer of the window, which keeps its canvas and its panels. A host that opened the window
  // again, as after a restart, sends the whole figure.
  const read = async () => {
    const reply = await rt.read(output, { from: applied, opened }, window).catch(() => undefined)
    if (reply?.kind !== 'messages' || !el.isConnected) return
    loading.hidden = reply.state !== 'loading'
    // The message says why there is no figure. A long one is cut off, so the tooltip shows all of it.
    status.textContent = reply.message || (reply.state === 'drawn' && reply.failures ? `${reply.failures} failed` : '')
    status.title = reply.message
    if (reply.state === 'no plot' || reply.state === 'failed') clear()
    if (!reply.messages.length) return
    const same = reply.opened === opened && reply.start === start
    // A window that the host opened again starts at the size that the subscription gave it.
    if (viewer && reply.opened !== opened) rt.write(output, size(), window)
    opened = reply.opened
    if (same) viewer!.receive(reply.messages)
    else if (viewer?.restart(reply.messages)) start = reply.start
    else {
      // A viewer whose graphics device was lost gives its place to a new one.
      viewer?.close()
      // The first viewer of the page can take seconds to open, after the host has drawn the figure.
      loading.hidden = false
      viewer = await openViewer(
        figure,
        reply.messages,
        message => rt.write(output, { input: message, opened }, window),
        // The figure takes the part of the window that the toolbar and the editor panel leave.
        figureSize => {
          plotted = figureSize
          // The next read says whether the host still changes the figure to this size.
          if (stop) rt.write(output, figureSize, window).then(() => queue(read))
        },
      ).finally(() => (loading.hidden = reply.state !== 'loading'))
      start = reply.start
    }
    applied = reply.range[1]
    rt.write(output, { confirmed: applied, opened }, window)
  }

  // The window has its size, changed it, or closed. A window hidden by a zoomed one has no size.
  // The viewer follows the size and the pixels of the screen; the figure in Julia needs the size alone.
  // The subscription opens the window in the host, with its size, and its end closes it.
  let stop: (() => void) | undefined
  const observer = new ResizeObserver(() => {
    if (!el.isConnected) {
      observer.disconnect()
      stop?.()
      return void queue(clear)
    }
    if (!figure.clientWidth || !figure.clientHeight) return
    if (!stop) return void (stop = rt.subscribe(output, () => queue(read), { id: window, get part() { return size() } }))
    // The viewer tells the size of the figure after the window resized.
    if (!viewer) rt.write(output, size(), window)
  })
  observer.observe(figure)
}
