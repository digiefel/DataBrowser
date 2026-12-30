// The declarations are in Julia: kind :makie, input items, state plot; kind :grafico, input items, code. Both views show a Makie figure, and the states limits,
// size and plots are of this renderer.
//
// A MakieView shows a plot that the project gives for the type of its items. Its state `plots`
// holds the labels of the plots that fit the items, and the command `plot.choose` writes the one
// that the user picks among them to the state `plot`.
//
// A GraficoView shows a plot made by `@plot`, which the user builds in the plot editor. Its code
// can be a file whose last value is the plot, such as
// `plots/grafico1.jl`, and the button with the name of the file opens a code view of the plot
// beside the window.
//
// The host has one figure for all windows that show the view, and WgpuMakie turns it into messages for the viewer in each
// window. The figure has the size of the window that the user works in, and `size.ts` scales it to fit the others. The messages are those of `plot_view.jl` in DataBrowserPlots:
//
//     Status, Draw         ──▶ the text beside the figure, and its viewer
//     Open, Input, Drawn   ◀── the window opened, what the user did, and the number of messages drawn
//
// In a GraficoView, the button Edit shows the plot editor beside the figure, with the message ShowEditor. It is a figure too, one for each window, with a viewer of its own,
// which gets its size with the message ResizeEditor.
// The user drags the line between the two to change the size of the editor, which every
// plot editor of this client then has: its width in pixels beside the figure, and its share of the height below it.

import { device } from '../../../WgpuMakie/web/host.js'
import { openViewer } from '../../../WgpuMakie/web/page.js'
import { followChoices, listed, ownMenus, type CodeChoice } from './choices'
import { commands } from './commands'
import { pick } from './picker'
import { renderer, type View } from './renderer'
import { whole, type Message, type Workspace, type Window } from './runtime'
import { sized } from './size'

const SIZE = 'clients/DataBrowserLive/editor'
const MIN_WIDTH = 200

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

// The button for the choices of a MakieView: the plots that fit its items and, if the view has several codes, those too. It shows what is picked, as in `Linear ∘ first_item`:
// the code `first_item` runs on the items, and `Linear` draws the result.
function makie(el: HTMLElement, ws: Workspace, view: View): HTMLElement {
  const chosen = document.createElement('button')
  chosen.className = 'choose'
  chosen.dataset.command = 'plot.choose'
  let codes: CodeChoice[] = []
  // The host draws the plot of the state `plot`, or the first plot that fits while the state is empty.
  const plots = (): string[] => (view.state.plots ?? []).map(String)
  const plot = () => (view.state.plot ? plots().find(value => value === view.state.plot) : plots()[0])
  const show = () => (chosen.textContent = [plot() ?? 'Plot', ...codes.filter(({ picked }) => picked).map(({ label }) => label)].join(' ∘ '))
  view.follow(['plots', 'plot'], show)
  followChoices(ws, view, found => {
    codes = found
    show()
  })
  choosers.set(el, () =>
    pick(
      'Plot',
      [
        ...listed(plots().map(label => ({ label, picked: label === plot() })), 'Plot', plot => view.write({ plot })),
        ...listed(codes, 'Code', choice => view.write({ choice })),
      ],
      run => run(),
    ),
  )
  return chosen
}

// The button with the name of the file of a GraficoView, which opens the code of the file beside
// the window. A view gets its file at the first edit in the plot editor. If the view has several plots or
// files, the button lists them, and its last entry opens the code.
function grafico(el: HTMLElement, ws: Workspace, view: View): HTMLElement {
  const code = document.createElement('button')
  const address = `views/${view.id}/code`
  const open = () => el.dispatchEvent(new CustomEvent('db-open', { bubbles: true, detail: { kind: 'code', inputs: { code: address } } }))
  let choices: CodeChoice[] = []
  let file = ''
  const show = () => {
    code.className = choices.length ? 'choose' : ''
    code.title = choices.length ? 'Choose the plot' : 'Show the code of the plot'
    code.textContent = choices.find(({ picked }) => picked)?.label ?? file.split('/').at(-1)!
    code.hidden = !choices.length && !file
  }
  followChoices(ws, view, found => {
    choices = found
    show()
  })
  ws.subscribe(address, async () => {
    const reply = await ws.read(address, { columns: ['file', 'picked'] })
    const picked = reply.kind === 'table' ? reply.table.toArray().find(choice => choice.picked) : undefined
    file = String(picked?.file ?? '')
    show()
  })
  code.onclick = event => {
    event.stopPropagation()
    if (!choices.length) return open()
    pick('Plot', [...listed(choices, 'Plot', choice => view.write({ choice })), { label: 'Show the code', group: 'Code', value: open }], run => run())
  }
  return code
}
for (const kind of ['makie', 'grafico']) ownMenus.add(kind)

// The zoom of each axis, the size of the figure and, for a MakieView, the plots that fit its items.
renderer('makie', (el, view, ws) => draw(el, ws, view, makie(el, ws, view)), { limits: {}, size: [], plots: [] })
renderer('grafico', (el, view, ws) => draw(el, ws, view, grafico(el, ws, view), true), { limits: {}, size: [] })

// Draw the figure of the view in `el`, below `button` and the status, with a spinner until it shows. If the
// view is `editable`, the button Edit is there too.
function draw(el: HTMLElement, ws: Workspace, view: View, button: HTMLElement, editable = false) {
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
  const divider = document.createElement('div')
  divider.className = 'divider'
  figures.append(figure, divider, editor)
  if (editable) resize(figures, divider, editor, ws)
  // A spinner in the middle of the figure while the host draws it and its viewer opens.
  const loading = document.createElement('i')
  loading.className = 'loading'
  loading.title = 'Loading'
  loading.hidden = true
  el.classList.add('plot')
  el.append(button, status, ...(editable ? [edit] : []), figures, loading)

  let window: Window | undefined
  let editing = false
  edit.onclick = event => {
    event.stopPropagation()
    window?.send('ShowEditor', { shown: !editing })
  }
  // Why no viewer opened, until the next one opens.
  let failure = ''
  // The web view of the desktop app on Linux, WebKitGTK, has no WebGPU, so no viewer opens there.
  const fail = (error: Error) => {
    console.error(error)
    loading.hidden = true
    status.textContent = status.title = failure = error.message
  }
  // The browser lost the graphics card, as after a reset of its driver or a long time in the background, and every
  // figure on it stopped. So the window opens again, with new figures. The pause keeps a card that is lost again and again from filling the time of the browser.
  const lost = async () => {
    if (!window) return
    close()
    loading.hidden = false
    await new Promise(resolve => setTimeout(resolve, 1000))
    if (el.isConnected && !window) open()
  }
  const send: Window['send'] = async (type, fields) => window?.send(type, fields)
  const plot = drawing(sized(figure, view, () => open()), send, lost)
  const controls = drawing(editor, send, lost)
  const receive = async ({ type, fields }: Message) => {
    if (type === 'Draw') {
      const drawn = fields.editor ? controls : plot
      if (!drawn.viewer) failure = ''
      return drawn.draw(fields).catch(fail)
    }
    loading.hidden = fields.state !== 'loading'
    // The message says why there is no figure. A long one is cut off, so the tooltip shows all of it.
    status.textContent = status.title = fields.message || failure
    edit.classList.toggle('on', (editing = fields.editing))
    editor.hidden = !editing
    if (!editing) controls.clear()
    if (fields.state === 'no plot' || fields.state === 'failed') plot.clear()
  }
  // The host makes the plot editor with its size. The viewer tells an open one a new size too.
  const tellSize = (to: Window | undefined) => {
    const { clientWidth: width, clientHeight: height } = editor
    if (width && height) to?.send('ResizeEditor', { width, height })
  }
  const open = () => {
    window = ws.open(view.id, receive, window => {
      window.send('Open', {})
      if (editing) window.send('ShowEditor', { shown: true })
      tellSize(window)
    })
  }
  const close = () => {
    window?.close()
    window = undefined
    plot.clear()
    controls.clear()
  }

  // The plot editor has its size, or the window closed.
  const observer = new ResizeObserver(() => {
    if (el.isConnected) return tellSize(window)
    observer.disconnect()
    close()
  })
  observer.observe(figure)
  observer.observe(editor)
}

// Let the user drag `divider` to resize `editor`, which is at the right of the figure or, in a narrow window, below it.
function resize(figures: HTMLElement, divider: HTMLElement, editor: HTMLElement, ws: Workspace) {
  type Size = { width?: number; height?: number }
  let size: Size = {}
  let dragged: Size | undefined
  const show = ({ width, height }: Size) => {
    editor.style.setProperty('--width', width ? `${width}px` : '')
    editor.style.setProperty('--height', height ? `${height * 100}%` : '')
  }
  divider.onpointerdown = event => {
    if (event.button !== 0) return
    divider.setPointerCapture(event.pointerId)
    dragged = size
  }
  divider.onpointermove = event => {
    if (!dragged) return
    const box = figures.getBoundingClientRect()
    const below = getComputedStyle(figures).flexDirection === 'column'
    dragged = below
      ? { ...size, height: Math.min(0.8, Math.max(0.2, (box.bottom - event.clientY) / box.height)) }
      : { ...size, width: Math.max(MIN_WIDTH, Math.round(box.right - event.clientX)) }
    show(dragged)
  }
  // The workspace gets the size once, at the end.
  divider.onpointerup = () => {
    if (dragged && dragged !== size) ws.write(SIZE, (size = dragged))
    dragged = undefined
  }
  divider.onpointercancel = () => {
    dragged = undefined
    show(size)
  }
  ws.subscribe(SIZE, async () => {
    size = JSON.parse(whole(await ws.read(SIZE)) ?? '{}')
    if (!dragged) show(size)
  })
}

// The figure in `el`, which `draw` draws from the messages Draw of the host. `lost` is called when the browser loses the graphics card.
function drawing(el: HTMLElement, send: Window['send'], lost: () => void) {
  const shown = {
    viewer: undefined as Awaited<ReturnType<typeof openViewer>> | undefined,
    // The number that the host gave the drawing on screen.
    figure: 0,
    async draw({ figure, bytes }: { figure: number; bytes: Uint8Array }) {
      const { viewer } = shown
      if (viewer && figure === shown.figure) return void viewer.receive([bytes])
      shown.figure = figure
      // Another drawing starts again in the viewer, which keeps its canvas. This does nothing when the browser has lost the graphics card, because `lost` then opens the window again.
      if (viewer) return void viewer.restart([bytes])
      // The first viewer of the web client can take seconds to open.
      const opened = await openViewer(el, [bytes], bytes => send('Input', { figure: shown.figure, bytes }), {
        applied: count => send('Drawn', { figure: shown.figure, count }),
      })
      // The window can close meanwhile.
      if (shown.figure !== figure) return opened.close()
      shown.viewer = opened
      device().then((card: { lost: Promise<unknown> }) => card.lost).then(() => shown.viewer === opened && lost())
    },
    clear() {
      shown.viewer?.close()
      shown.viewer = undefined
      shown.figure = 0
    },
  }
  return shown
}
