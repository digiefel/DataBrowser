// A terminal belongs to the client: the command `terminal.new` gives it an id, and a window of the
// layout shows it as `terminal/<id>`. Its process runs in the desktop app DataBrowserLive, which owns the
// addresses that start with `terminal/` followed by the id of the terminal:
//
//     terminal/<id>/status ──▶ open the terminal when the server does not hold it
//     terminal/<id>/screen ──▶ the emulator (ghostty.ts) starts from this snapshot of the screen
//     terminal/<id>/output ──▶ the emulator reads the output after the snapshot, and the size at which
//                              the process printed it ──▶ the canvas, one cell at a time
//     terminal/<id>/size   ◀── the rows and columns that fit the window
//     terminal/<id>/input  ◀── keys and pasted text
//
// The desktop app runs an emulator of its own for each terminal, which holds the whole screen and
// scrollback, saves them as a snapshot, and answers the questions of the process. When the app
// starts again, a terminal comes back with its old screen, in the state `ended`, without a
// process: the window shows a button that starts a new shell on that screen.
//
// A REPL of the workspace, which `repl.new` opens as `repl/<id>`, runs in the Julia host, on the
// terminal `terminal/<id>` of the desktop app. The window shows that terminal, and asks the host
// to start the REPL with `repl.start`.
//
// A drag selects text, a double click a word and a triple click a line. The selected text goes into
// the text area that takes the keys, where the system copies it, as with Cmd+C.
//
// Several windows can show one terminal, which has one size, as its process lays out the text for it:
// the size of the window that the user uses.
//
// The terminal `terminal/main` shows the REPL of the terminal where Julia started, which shows the
// same text at the same time and answers the questions of the process. A window never starts it.
//
// TODO: send the mouse to a process that asks for it.
// TODO: a key that copies on Linux and Windows, where Ctrl+C goes to the process.
// TODO: follow a change of the appearance of the system from light to dark.

import { onPixels } from '../../../WgpuMakie/web/pixels.js'
import './terminal.css'
import { bound, keyName, run } from './commands'
import { BOLD, Emulator, FAINT, INVERSE, INVISIBLE, ITALIC, load, STRIKETHROUGH, UNDERLINE } from './ghostty'
import { renderer } from './renderer'
import { whole } from './runtime'
import { SharedSize } from './size'
import { THEME_CHANGED } from './theme'

// The bytes of the output that a window reads when it opens, and the bytes that one read asks for.
const TAIL = 1 << 20
const CHUNK = 1 << 19
// The bytes of output that the terminal server keeps; beyond them, it drops the oldest. A window
// that falls further behind starts again from a snapshot of the screen.
const LIMIT = 16 << 20
// The first 16 colors of a terminal, by their names in the style sheet.
const NAMES = ['black', 'red', 'green', 'yellow', 'blue', 'magenta', 'cyan', 'white']
const PALETTE = [...NAMES, ...NAMES.map(name => `bright-${name}`)].map(name => `--terminal-${name}`)

const hex = (color: number) => `#${color.toString(16).padStart(6, '0')}`

export default renderer('terminal', async (el, view, ws) => {
  // The terminal of the window, also for the REPL `repl/<id>`.
  const repl = view.id.startsWith('repl/')
  const address = repl ? `terminal/${view.id.slice(5)}` : view.id
  const canvas = document.createElement('canvas')
  const input = document.createElement('textarea')
  const status = document.createElement('div')
  status.className = 'status'
  // A terminal that came back without its process starts a new shell with this button.
  const again = document.createElement('button')
  again.className = 'again'
  again.textContent = 'Restart shell'
  again.hidden = true
  el.classList.add('terminal')
  el.append(canvas, input, status, again)
  const context = canvas.getContext('2d', { alpha: false })!
  // The state of the process, `''` until it is known, and the emulator, which exists once the window has
  // read the first output.
  let state = ''
  let emulator: Emulator
  // What the user typed before the process ran and the emulator had the first output: each function
  // gives the bytes of one key, or a text.
  const early: (() => string)[] = []
  const type = (text: () => string) => {
    if (state === 'exited' || state === 'ended') return
    early.push(text)
    typeEarly()
  }
  const typeEarly = () => {
    // A shell that the user starts later does not get what was typed for the one that ended.
    if (state === 'exited' || state === 'ended') early.length = 0
    if (state === 'running' && emulator) for (const text of early.splice(0)) send(text())
  }
  input.addEventListener('keydown', event => {
    // Cmd+Delete deletes to the start of the line, which is Ctrl+U for a process, as in Ghostty.
    if (event.metaKey && event.code === 'Backspace') {
      event.preventDefault()
      return type(() => '\x15')
    }
    if ((event.altKey && bound(event)) || event.metaKey) return
    // A key that starts or continues a letter of several keys, such as ´ before e, or a word of an
    // input method, gives its text to the field. Safari marks the last one only by its code, 229.
    if (event.isComposing || event.key === 'Dead' || event.keyCode === 229) return
    event.preventDefault()
    // Ctrl+D closes a window of the main REPL, as Ctrl+D closes the window of a shell, and leaves the
    // REPL running in the terminal where Julia started: ending it would end Julia.
    if (address === 'terminal/main' && keyName(event) === 'Ctrl+D') return run('window.close')
    type(() => emulator.key(event))
  })
  // The text that reaches the field without a key of its own: a letter of several keys, a word of an input
  // method, an emoji or dictated text.
  const typed = () => {
    const text = input.value
    input.value = ''
    // The field had the selected text, which the typed text has replaced.
    emulator?.deselect()
    type(() => text)
  }
  input.addEventListener('input', event => (event as InputEvent).isComposing || typed())
  input.addEventListener('compositionend', typed)
  input.addEventListener('paste', event => {
    event.preventDefault()
    const text = event.clipboardData?.getData('text') ?? ''
    type(() => emulator.paste(text))
  })
  // The window has the keyboard focus, and passes it to the terminal.
  const parent = el.parentElement
  const focus = () => (el.isConnected ? input.focus({ preventScroll: true }) : parent?.removeEventListener('focus', focus))
  parent?.addEventListener('focus', focus)
  el.addEventListener('pointerdown', event => {
    event.preventDefault()
    focus()
  })
  if (document.activeElement === parent) focus()

  await load()
  if (!el.isConnected) return

  // The font and the colors come from the style sheet. A cell is a whole number of pixels of the screen wide.
  const css = (name: string) => {
    canvas.style.color = `var(${name})`
    const [red, green, blue] = getComputedStyle(canvas).color.match(/[\d.]+/g)!.map(Number)
    return (red << 16) | (green << 8) | blue
  }
  const readLook = () => {
    const style = getComputedStyle(el)
    const font = `${style.fontSize} ${style.fontFamily}`
    context.font = font
    const metrics = context.measureText('M')
    const ascent = Math.round(metrics.fontBoundingBoxAscent)
    return {
      font, ascent, width: metrics.width, cellHeight: ascent + Math.round(metrics.fontBoundingBoxDescent),
      // The space around the cells, in pixels.
      margin: parseFloat(style.getPropertyValue('--inset')),
      foreground: css('--text'), background: css('--background'), accent: css('--accent'), selection: css('--selected'), palette: PALETTE.map(css),
    }
  }
  let look = readLook()
  const widthOfCell = () => Math.round(look.width * devicePixelRatio) / devicePixelRatio
  // The rows and columns that fit the window.
  const fit = () => ({ rows: Math.max(1, Math.floor((el.clientHeight - 2 * look.margin) / look.cellHeight)), columns: Math.max(2, Math.floor((el.clientWidth - 2 * look.margin) / widthOfCell())) })

  // The emulator holds the output from the position `first` to the position `position`, where
  // a position is the number of bytes printed before a byte. `kept` is the first position
  // that the server still keeps.
  let first = 0
  let position = -1
  let kept = 0
  // The title that the program set last.
  let title = ''
  let size = fit()
  const shared = new SharedSize(el, () => [fit().rows, fit().columns], () => [size.rows, size.columns], ([rows, columns]) => ws.write(`${address}/size`, { rows, columns }))
  // Start the emulator again to read the output from the position `from`: empty, or with the
  // screen of `snapshot`, which ends at `from`.
  let snapshotted = false
  const restart = (from: number, snapshot?: Uint8Array) => {
    emulator?.free()
    emulator = new Emulator(size.columns, size.rows, snapshot)
    emulator.colors(look.foreground, look.background, look.palette)
    if (snapshot) size = { columns: emulator.columns, rows: emulator.rows }
    first = position = from
    snapshotted = !!snapshot
    all = true
    typeEarly()
  }
  // Start from the snapshot of the screen. The result says whether it did.
  const fromScreen = async () => {
    const reply = await ws.read(`${address}/screen`).catch(() => undefined)
    if (reply?.kind !== 'snapshot' || !el.isConnected) return false
    restart(Number(reply.position), reply.bytes)
    return true
  }

  // Draw the rows that changed, at most once for each frame of the screen.
  let all = true
  let waiting = false
  const draw = () => {
    if (waiting) return
    waiting = true
    requestAnimationFrame(() => {
      waiting = false
      if (!el.isConnected || !emulator) return
      const [width, height, scale, cellWidth] = [el.clientWidth, el.clientHeight, devicePixelRatio, widthOfCell()]
      if (canvas.width !== Math.round(width * scale) || canvas.height !== Math.round(height * scale)) {
        Object.assign(canvas, { width: Math.round(width * scale), height: Math.round(height * scale) })
        Object.assign(canvas.style, { width: `${width}px`, height: `${height}px` })
        all = true
      }
      context.setTransform(scale, 0, 0, scale, 0, 0)
      context.textBaseline = 'alphabetic'
      const { font, ascent, cellHeight, margin, foreground, background, accent, selection } = look
      const fill = (color: number, x: number, y: number, w: number, h: number) => {
        context.fillStyle = hex(color)
        context.fillRect(x, y, w, h)
      }
      if (all) fill(background, 0, 0, width, height)
      const cursor = emulator.draw(
        all,
        y => fill(background, 0, margin + y * cellHeight, width, cellHeight),
        (x, y, text, fg, bg, style, selected) => {
          // A cell without a color has the color of the terminal, and an inverse cell swaps its two colors.
          if (fg < 0) fg = foreground
          if (bg < 0) bg = background
          if (style & INVERSE) [fg, bg] = [bg, fg]
          if (selected) [fg, bg] = [foreground, selection]
          const [left, top] = [margin + x * cellWidth, margin + y * cellHeight]
          if (bg !== background) fill(bg, left, top, cellWidth, cellHeight)
          if (!text || style & INVISIBLE) return
          context.font = `${style & ITALIC ? 'italic ' : ''}${style & BOLD ? 'bold ' : ''}${font}`
          context.globalAlpha = style & FAINT ? 0.5 : 1
          context.fillStyle = hex(fg)
          context.fillText(text, left, top + ascent)
          if (style & UNDERLINE) context.fillRect(left, top + ascent + 1, cellWidth, 1)
          if (style & STRIKETHROUGH) context.fillRect(left, top + Math.round(cellHeight / 2), cellWidth, 1)
          context.globalAlpha = 1
        },
      )
      all = false
      // The cursor is a block while the terminal has the keyboard focus, and a frame otherwise.
      if (!cursor || state !== 'running') return
      const [left, top] = [margin + cursor.x * cellWidth, margin + cursor.y * cellHeight]
      context.globalAlpha = 0.6
      if (document.activeElement !== input) {
        context.strokeStyle = hex(accent)
        context.strokeRect(left + 0.5, top + 0.5, cellWidth - 1, cellHeight - 1)
      } else fill(accent, left, top, cursor.bar ? 2 : cellWidth, cellHeight)
      context.globalAlpha = 1
    })
  }

  // The reads of the output run one after the other.
  let reading: Promise<unknown> = Promise.resolve()
  const queue = (f: () => Promise<unknown>) => (reading = reading.then(f).catch(error => console.error(error)))
  // Read the output from `position` to its end.
  const read = async () => {
    for (;;) {
      // The read fails while the server does not hold the terminal.
      const reply = await ws.read(`${address}/output`, { range: [Math.max(position, 0), position < 0 ? 0 : position + CHUNK] }).catch(() => undefined)
      if (reply?.kind !== 'bytes' || !el.isConnected) return
      kept = reply.start ?? 0
      let bytes = reply.bytes
      // The first read, and a read after the output that the window still needed was dropped,
      // starts from a snapshot of the screen. Without one, it starts at the last bytes of the output.
      if (position < 0 || (snapshotted && position < kept)) {
        if (!(await fromScreen())) restart(Math.max(kept, reply.total - TAIL))
        continue
      }
      // A read that starts inside the output, and not at the end of a snapshot, starts after the end of a line.
      if (position === first && first > kept && !snapshotted) bytes = bytes.subarray(bytes.indexOf(10) + 1)
      // The process laid these bytes out for the size that the terminal had.
      const { rows = size.rows, columns = size.columns } = reply
      if (rows !== size.rows || columns !== size.columns) {
        size = { rows, columns }
        shared.changed([rows, columns])
        emulator.resize(columns, rows)
        all = true
      }
      emulator.write(bytes)
      position = reply.range[1]
      draw()
      // The window shows the title that the program sets, unless the terminal has a label.
      const set = emulator.title()
      if (set !== title) el.dispatchEvent(new CustomEvent('db-title', { bubbles: true, detail: (title = set) }))
      if (reply.resized) continue
      if (position >= reply.total) return
      if (!reply.bytes.length) return
    }
  }
  ws.subscribe(`${address}/output`, () => queue(read))

  const resize = () => {
    if (state === 'running') shared.update()
    draw()
  }

  // Open the terminal, or start the REPL. A terminal saved in an earlier session comes back with
  // its screen and without a process; a new one starts the shell of the user in the folder of the
  // workspace. `terminal.start` starts a shell in a terminal that has none. The snapshot goes to
  // the folder that the window names, where the next session finds it. A terminal or a REPL that
  // runs stays as it is.
  const start = async (name: 'terminal.open' | 'terminal.start') => {
    if (address === 'terminal/main') return void (status.textContent = 'No main REPL')
    const started = repl
      ? ws.request(view.id, 'repl.start', fit())
      : ws.request(address, name, { command: '', args: [], folder: window.databrowserFolder ?? '', outputs: window.databrowserTerminalOutputs ?? '', env: { DATABROWSER_URL: window.databrowser!.replace(/^ws/, 'http') }, limit: LIMIT, ...fit() })
    await started.catch(error => (status.textContent = error.message))
  }
  again.addEventListener('click', () => void start('terminal.start'))
  again.addEventListener('pointerdown', event => event.stopPropagation())
  // A process that exited, also while no client ran, closes the windows that show it.
  ws.subscribe(`${address}/status`, async () => {
    state = whole(await ws.read(`${address}/status`)).state
    again.hidden = state !== 'ended'
    // A restored terminal prints nothing until it starts: the window reads its screen now.
    if (state === 'ended' && position < 0) queue(read)
    if (state === 'exited') return void el.dispatchEvent(new CustomEvent('db-exited', { bubbles: true }))
    if (state === 'absent') await start('terminal.open')
    if (state === 'running') shared.open()
    typeEarly()
    draw()
  })

  // The window closed, changed its size, or moved to a screen with other pixels.
  const stop = onPixels(el, () => {
    if (el.isConnected) return resize()
    stop()
    window.removeEventListener(THEME_CHANGED, relook)
    emulator?.free()
  })
  const relook = () => {
    look = readLook()
    emulator?.colors(look.foreground, look.background, look.palette)
    all = true
    resize()
  }
  window.addEventListener(THEME_CHANGED, relook)

  // The keys go to the process, except the keys with Alt that run a command of the shell and the
  // keys with Cmd, which the system takes too, such as the one that pastes. A key without Alt goes
  // to the process, as Ctrl+C and F1, also where it runs a command in the other windows.
  const send = (text: string) => {
    if (!text) return
    if (emulator.scrolled()) emulator.scroll('bottom')
    if (input.value) (input.value = ''), emulator.deselect()
    resize()
    ws.write(`${address}/input`, text)
    draw()
  }
  // The mouse selects text while its left button is down.
  let mouse: { x: number; y: number; timer: number } | undefined
  const select = (type: 'press' | 'drag' | 'release' | 'tick') => {
    if (!mouse || !emulator) return
    const scale = devicePixelRatio
    const { left, top } = el.getBoundingClientRect()
    const geometry = { cellWidth: widthOfCell() * scale, cellHeight: look.cellHeight * scale, margin: look.margin * scale, height: el.clientHeight * scale }
    if (!emulator.mouse(type, (mouse.x - left) * scale, (mouse.y - top) * scale, geometry)) return
    all = true
    draw()
  }
  el.addEventListener('pointerdown', event => {
    if (event.button !== 0) return
    el.setPointerCapture(event.pointerId)
    clearInterval(mouse?.timer)
    mouse = { x: event.clientX, y: event.clientY, timer: window.setInterval(() => select('tick'), 30) }
    select('press')
  })
  el.addEventListener('pointermove', event => {
    if (!mouse) return
    Object.assign(mouse, { x: event.clientX, y: event.clientY })
    select('drag')
  })
  el.addEventListener('lostpointercapture', () => {
    if (!mouse) return
    select('release')
    clearInterval(mouse.timer)
    mouse = undefined
    input.value = emulator?.selected() ?? ''
    input.select()
  })
  input.addEventListener('focus', () => {
    resize()
    all = true
  })
  input.addEventListener('blur', () => {
    all = true
    draw()
  })

  // The wheel scrolls through the lines that the emulator holds.
  let turned = 0
  el.addEventListener('wheel', event => {
    event.preventDefault()
    turned += event.deltaY / look.cellHeight
    const lines = Math.trunc(turned)
    if (!lines || !emulator) return
    turned -= lines
    emulator.scroll(lines)
    draw()
  }, { passive: false })
})
