// The declarations are in Julia: kind :makie, input items, state plot, plots and limits; kind
// :grafico, input items, state plot, file and limits. Both views show a Makie figure.
//
// A MakieView shows a plot that the project gives for the type of its items. Its state `plots`
// holds the labels of the plots that fit the items, and the command `plot.choose` writes the one
// that the user picks among them to the state `plot`.
//
// A GraficoView shows a plot made by `@plot`, which the user builds in the plot editor. Its state
// `file` holds the path of the file whose code makes the plot, such as
// `plots/grafico1.jl`, and the button with the name of the file opens a code view of that file
// beside the window.
//
// Each window that shows the view is a plot window of the host, with a figure of its own. The
// window follows the output of the view, `view/<id>/output`, under an id of its own, and the host
// makes the messages that draw its figure, which the viewer of WgpuMakie draws:
//
//     read view/<id>/output    ──▶ viewer ──▶ canvas
//     write view/<id>/output   ◀── viewer ◀── mouse, keyboard and fingers: the messages drawn,
//                                             and what the user did
//
// In a GraficoView, the button Edit shows the plot editor beside the figure. It is a figure too, with a viewer of its own at
// the address `view/<id>/output/editor`.

import { openViewer } from '../../../WgpuMakie/web/page.js'
import { commands } from './commands'
import { pick } from './picker'
import { renderer, type View } from './renderer'
import { whole, type Reply, type Runtime } from './runtime'

// For each plot on screen, the function that opens the picker of its plots.
const choosers = new WeakMap<Element, () => void>()

// Choose the plot of the focused window among the plots that fit its items.
commands.set('plot.choose', {
  title: 'Choose plot',
  run: () => choosers.get(document.querySelector('db-window.focused .plot')!)?.(),
})

// Show the plot editor of the focused window, a GraficoView, or hide it.
commands.set('plot.edit', {
  title: 'Edit plot',
  run: () => document.querySelector<HTMLButtonElement>('db-window.focused .plot > .edit')?.click(),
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
renderer('grafico', (el, rt, view) => draw(el, rt, view, grafico(el, rt, view), true))

type Messages = Extract<Reply, { kind: 'messages' }>

// Draw the figure of the view in `el`, below `button` and the status, with a spinner until it shows. If the
// view is `editable`, the button Edit is there too.
function draw(el: HTMLElement, rt: Runtime, view: View, button: HTMLElement, editable = false) {
  const status = document.createElement('span')
  const edit = document.createElement('button')
  edit.className = 'edit'
  edit.textContent = 'Edit'
  edit.dataset.command = 'plot.edit'
  const figure = document.createElement('div')
  const editor = document.createElement('div')
  editor.className = 'editor'
  editor.hidden = true
  // The editor takes each key that its window gets, such as Ctrl+Z, which takes back an edit there.
  editor.addEventListener('keydown', event => {
    event.stopPropagation()
    // In a text field of the editor, this selects its text. The browser or webview would also select all other text of the web client.
    if ((event.ctrlKey || event.metaKey) && event.key === 'a') event.preventDefault()
  })
  const figures = document.createElement('div')
  figures.append(figure, editor)
  // A spinner in the middle of the figure while the host draws it and its viewer opens.
  const loading = document.createElement('i')
  loading.className = 'loading'
  loading.title = 'Loading'
  loading.hidden = true
  el.classList.add('plot')
  el.append(button, status, ...(editable ? [edit] : []), figures, loading)

  const output = `view/${view.id}/output`
  // The id of this window in the host, which keeps the figures for it.
  const window = crypto.randomUUID()
  let editing = false
  edit.onclick = event => {
    event.stopPropagation()
    rt.write(output, { editing: !editing }, window)
  }
  let stop: (() => void) | undefined
  let stopEditor: (() => void) | undefined
  // Why no viewer opened, until the next one opens.
  let failure = ''
  const show = (reply: Messages, opens: boolean) => {
    if (opens) failure = ''
    loading.hidden = reply.state !== 'loading' && !opens
    // The message says why there is no figure. A long one is cut off, so the tooltip shows all of it.
    status.textContent = reply.message || failure || (reply.state === 'drawn' && reply.failures ? `${reply.failures} failed` : '')
    status.title = reply.message || failure
    edit.classList.toggle('on', (editing = reply.editing))
    if (editor.hidden !== editing) return
    editor.hidden = !editing
    if (editing) stopEditor = follow(editor, rt, `${output}/editor`, window, () => {}, fail)
    else stopEditor?.()
  }

  // The web view of the desktop app on Linux, WebKitGTK, has no WebGPU, so no viewer opens there.
  const fail = (error: Error) => {
    console.error(error)
    loading.hidden = true
    status.textContent = status.title = failure = error.message
  }

  // The window has its size, or closed. A window hidden by a zoomed one has no size.
  const observer = new ResizeObserver(() => {
    if (!el.isConnected) {
      observer.disconnect()
      stopEditor?.()
      stop?.()
    } else if (figure.clientWidth && figure.clientHeight) stop ??= follow(figure, rt, output, window, show, fail)
  })
  observer.observe(figure)
}

// Draw in `el` the figure that the host keeps at `address` for the window `window`, until the caller
// calls the function returned. `show` gets each reply of the host, and whether a viewer opens for it, and
// `fail` the error when the figure cannot be drawn.
// The subscription makes the figure in the host, with the size of `el`, and its end deletes it.
function follow(el: HTMLElement, rt: Runtime, address: string, window: string, show: (reply: Messages, opens: boolean) => void, fail: (error: Error) => void) {
  const size = () => ({ width: el.clientWidth, height: el.clientHeight })
  // The viewer of the figure on screen, the opening of the window in the host and the number of
  // messages before that figure, and the number of messages that the viewer has got.
  let viewer: Awaited<ReturnType<typeof openViewer>> | undefined
  let opened = -1
  let start = -1
  let received = 0
  let ended = false
  const clear = () => {
    viewer?.close()
    viewer = undefined
    start = -1
  }

  // Give the viewer the messages that it lacks. A new figure starts again in the viewer, which keeps its
  // canvas. A host that opened the window again, as after a restart, sends the whole figure.
  const read = async () => {
    const reply = await rt.read(address, { from: received, opened }, window).catch(() => undefined)
    if (reply?.kind !== 'messages' || ended) return
    const same = reply.opened === opened && reply.start === start
    const opens = reply.messages.length > 0 && !viewer
    show(reply, opens)
    if (reply.state === 'no plot' || reply.state === 'failed') clear()
    if (!reply.messages.length) return
    opened = reply.opened
    start = reply.start
    received = reply.range[1]
    if (same && viewer) return viewer.receive(reply.messages)
    if (viewer?.restart(reply.messages)) return
    // A viewer whose graphics device was lost gives its place to a new one.
    viewer?.close()
    // The first viewer of the web client can take seconds to open, after the host has drawn the figure.
    viewer = await openViewer(el, reply.messages, input => rt.write(address, { input, opened }, window), {
      applied: count => rt.write(address, { confirmed: start + count, opened }, window),
    })
    if (opens) show(reply, false)
    if (ended) clear()
  }
  // Creating a viewer takes a while, so each reply waits for the one before it.
  let last: Promise<unknown> = Promise.resolve()
  const queue = (f: () => unknown) => (last = last.then(f).catch(fail))
  const stop = rt.subscribe(address, () => queue(read), { id: window, get part() { return size() } })
  // The viewer tells its figure the size, and the host makes the next figure with it. The next read says whether
  // the host still changes the figure to this size.
  const observer = new ResizeObserver(() => {
    if (el.clientWidth && el.clientHeight) rt.write(address, size(), window).then(() => queue(read)).catch(fail)
  })
  observer.observe(el)
  return () => {
    ended = true
    observer.disconnect()
    stop()
    queue(clear)
  }
}
