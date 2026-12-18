// The declaration is in Julia: kind :plot, input items, state plot and plots.
// The state `plot` holds a plot made by `@plot`, or the label of a registered plot. The state
// `plots` holds the labels of the registered plots that fit the items, and the command
// `plot.choose` writes the one that the user picks among them to the state `plot`. The picker also
// offers a new plot made by `@plot`, which the host makes with the request `plot.new`, and which the
// user builds in the plot editor of the viewer. The state `file` holds the path of the file whose code
// makes the plot, such as `plots/plot.jl`, and the button `Code` opens a code view of that file beside
// the window.
//
// Each window that shows the view is a plot window of the host, with a figure of its own. The
// host makes the messages that draw the figure, and the viewer of WgpuMakie draws them:
//
//     plot/<id>/output ──▶ viewer ──▶ canvas        plot/<id>/confirmed ◀── the messages applied
//     plot/<id>/input  ◀── viewer ◀── mouse         plot/<id>/size      ◀── the size of the figure
//
// The toolbar and the editor panel of the viewer take part of the window, and the figure the rest.

import { openViewer } from '../viewer/viewer.js'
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
  chosen.dataset.command = 'plot.choose'
  const code = document.createElement('button')
  code.className = 'code'
  code.textContent = 'Code'
  code.title = 'Show the code of the plot'
  const status = document.createElement('span')
  const figure = document.createElement('div')
  // A spinner in the middle of the figure while the host draws it.
  const loading = document.createElement('i')
  loading.className = 'loading'
  loading.title = 'Loading'
  loading.hidden = true
  el.classList.add('plot')
  el.append(chosen, code, status, figure, loading)

  // The host draws the plot of the state `plot`, or the first plot that fits while the state is empty.
  let plots: string[] = []
  let plot = ''
  let grafico = false // whether the state `plot` holds a plot made by `@plot`
  let file = '' // the file of the plot, which the host draws in place of the state `plot`
  const label = () => {
    chosen.textContent = file
      ? file.split('/').at(-1)!
      : grafico ? 'Grafico plot' : ((plot ? plots.find(value => value === plot) : plots[0]) ?? 'No plot')
    code.hidden = !file
  }
  rt.subscribe(view.state.file, async () => {
    const reply = await rt.read(view.state.file)
    file = reply.kind === 'text' ? reply.text : ''
    label()
  })
  // The window that shows the code opens beside this one.
  code.onclick = event => {
    event.stopPropagation()
    el.dispatchEvent(new CustomEvent('db-open', { bubbles: true, detail: { kind: 'code', settings: { file } } }))
  }
  rt.subscribe(view.state.plots, async () => {
    plots = [...(whole(await rt.read(view.state.plots)) ?? [])].map(String)
    label()
  })
  rt.subscribe(view.state.plot, async () => {
    const reply = await rt.read(view.state.plot)
    grafico = reply.kind !== 'text'
    plot = reply.kind === 'text' ? reply.text : ''
    label()
  })
  const NEW = { new: true }
  choosers.set(el, () =>
    pick<string | typeof NEW>(
      'Plot',
      [...plots.map(value => ({ label: value, value })), { label: 'New Grafico plot', value: NEW }],
      value => {
        if (value === NEW) return rt.request(address, 'plot.new')
        // A registered plot takes the place of the file.
        rt.write(view.state.file, '')
        rt.write(view.state.plot, value)
      },
    ),
  )

  const address = `plot/${crypto.randomUUID()}`
  // The size of the figure: the part of the window that the viewer leaves to it, or the whole window
  // before the first viewer opens.
  let plotted: { width: number; height: number } | undefined
  const size = () => plotted ?? { width: figure.clientWidth, height: figure.clientHeight }
  // The viewer of the figure on screen, the number of messages that came before that figure, and
  // the number of messages applied.
  let viewer: Awaited<ReturnType<typeof openViewer>> | undefined
  let start = -1
  let applied = 0
  const clear = () => {
    viewer?.close()
    viewer = undefined
    start = -1
  }
  // Creating a viewer takes a while, so each change of the viewer waits for the one before it.
  let last: Promise<unknown> = Promise.resolve()
  const queue = (f: () => unknown) => (last = last.then(f).catch(error => (status.textContent = String(error.message ?? error))))

  // Give the viewer the messages that it lacks. A new figure starts again in the viewer of the
  // window, which keeps its canvas and its panels.
  const read = async (revision: number) => {
    const reply = await rt.read(`${address}/output`, { range: [applied, Math.max(applied, revision)] }).catch(() => undefined)
    if (reply?.kind !== 'messages' || !reply.messages.length || !el.isConnected) return
    if (reply.start === start) viewer!.receive(reply.messages)
    else if (viewer?.restart(reply.messages)) start = reply.start
    else {
      // A viewer whose graphics device was lost gives its place to a new one.
      viewer?.close()
      viewer = await openViewer(
        figure,
        reply.messages,
        message => rt.write(`${address}/input`, message),
        // The figure takes the part of the window that the toolbar and the editor panel leave.
        figureSize => {
          plotted = figureSize
          if (opened) rt.write(`${address}/size`, figureSize)
        },
      )
      start = reply.start
    }
    applied = reply.range[1]
    rt.write(`${address}/confirmed`, applied)
  }

  const open = () => {
    rt.subscribe(`${address}/output`, revision => queue(() => read(revision)))
    rt.subscribe(`${address}/status`, () =>
      queue(async () => {
        const { state, message, failures } = whole(await rt.read(`${address}/status`))
        loading.hidden = state !== 'loading'
        status.textContent = state === 'failed' ? message : state === 'drawn' && failures ? `${failures} failed` : ''
        if (state === 'no plot' || state === 'failed') clear()
        if (state !== 'absent') return
        // The window is new, or the host started again and counts its messages from 0.
        clear()
        applied = 0
        await rt.request(address, 'plot.open', { view: view.id, ...size() })
      }),
    )
  }

  // The window has its size, changed it, or closed. A window hidden by a zoomed one has no size.
  // The viewer follows the size and the pixels of the screen; the figure in Julia needs the size alone.
  let opened = false
  const observer = new ResizeObserver(() => {
    if (!el.isConnected) {
      observer.disconnect()
      if (opened) rt.request(address, 'plot.close').catch(() => {})
      return void queue(clear)
    }
    if (!figure.clientWidth || !figure.clientHeight) return
    if (!opened) {
      opened = true
      return open()
    }
    // The viewer tells the size of the figure after the window resized.
    if (!viewer) rt.write(`${address}/size`, size())
  })
  observer.observe(figure)
})
