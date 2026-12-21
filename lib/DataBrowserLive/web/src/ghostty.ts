// libghostty-vt, the terminal emulator of Ghostty, for the terminal renderer. An emulator takes
// the bytes that a process prints and keeps the screen that they describe: a grid of cells, each
// with a character and its colors. It draws nothing; `terminal.ts` draws the cells.
//
//     bytes of the output ──▶ Emulator.write ──▶ the grid ──▶ Emulator.draw ──▶ one call for each cell
//     a key pressed       ──▶ Emulator.key   ──▶ the text to send to the process
//     the mouse           ──▶ Emulator.mouse ──▶ the selection ──▶ Emulator.selected ──▶ the text to copy
//
// The library is the WebAssembly file `ghostty-vt.wasm`, which `npm install` downloads. Its
// functions are those of the C header `ghostty/vt.h` (https://libghostty.tip.ghostty.org), and a
// number passed to them below is a value of an enum of that header, named in a comment.

import url from './ghostty-vt.wasm?url'

/** The bits of the `style` of a cell. `UNDERLINE` covers the three bits of the kind of underline. */
export const BOLD = 1, ITALIC = 2, FAINT = 4, INVERSE = 16, INVISIBLE = 32, STRIKETHROUGH = 64, UNDERLINE = 0x700

/** The place of the cursor in the grid, and whether the process asked for a bar in place of a block. */
export type Cursor = { x: number; y: number; bar: boolean }

/** Where the cells lie on the canvas, in pixels of the screen: the size of a cell, the space around the cells, and the height of the canvas. */
export type Geometry = { cellWidth: number; cellHeight: number; margin: number; height: number }

// The functions and the memory of the library, and a view of the memory, which is replaced when the memory grows.
let lib: any
let memory: DataView
const view = () => (memory.buffer === lib.memory.buffer ? memory : (memory = new DataView(lib.memory.buffer)))
const bytes = (at: number, length: number) => new Uint8Array(lib.memory.buffer, at, length)
// 256 bytes for the arguments and the results of the calls, at a multiple of 16, and the place where a constructor leaves its object.
let scratch = 0
let slot = 0
// The values of the enum GhosttyKey by name, such as `ARROW_UP`.
let keyCodes: Record<string, number> = {}
// The function of each terminal that sends its answers to the process, and the place in the
// table of functions of the library of the function that calls them.
const answers = new Map<number, (text: string) => void>()
let answer = 0
let loading: Promise<void> | undefined

/** Load the library. An `Emulator` can be made after the promise resolves. */
export function load(): Promise<void> {
  return (loading ??= (async () => {
    const { instance } = await WebAssembly.instantiate(await (await fetch(url)).arrayBuffer())
    lib = instance.exports
    memory = new DataView(lib.memory.buffer)
    scratch = (lib.ghostty_wasm_alloc(272) + 15) & ~15
    slot = lib.ghostty_wasm_alloc_opaque()
    const json = lib.ghostty_type_json()
    keyCodes = JSON.parse(new TextDecoder().decode(bytes(json, new Uint8Array(lib.memory.buffer).indexOf(0, json) - json))).types.GhosttyKey.values

    // The library calls back through its table of functions, which takes only functions of
    // WebAssembly. These bytes are a module that exports the function it imports, with the
    // signature of GhosttyTerminalWritePtyFn: (terminal, userdata, bytes, length).
    const module = new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0, 1, 8, 1, 96, 4, 127, 127, 127, 127, 0, 2, 7, 1, 1, 101, 1, 102, 0, 0, 7, 5, 1, 1, 102, 0, 0])
    const f = (terminal: number, _: number, at: number, length: number) => answers.get(terminal)?.(new TextDecoder().decode(bytes(at, length)))
    answer = lib.__indirect_function_table.grow(1)
    lib.__indirect_function_table.set(answer, new WebAssembly.Instance(new WebAssembly.Module(module), { e: { f } }).exports.f)
  })())
}

// A new object of the library, such as a terminal: the result of the constructor `name`.
function make(name: string, ...args: number[]): number {
  if (lib[name](0, slot, ...args)) throw new Error(`${name} failed`)
  return lib.ghostty_wasm_take_opaque(slot)
}

// A new terminal with the state in `snapshot`.
function restore(snapshot: Uint8Array): number {
  const at = lib.ghostty_wasm_alloc(snapshot.length)
  bytes(at, snapshot.length).set(snapshot)
  try {
    const decoder = make('ghostty_snapshot_decoder_new_buf', at, snapshot.length)
    try {
      if (lib.ghostty_snapshot_decoder_decode(decoder, slot)) throw new Error('ghostty_snapshot_decoder_decode failed')
      return lib.ghostty_wasm_take_opaque(slot)
    } finally {
      lib.ghostty_snapshot_decoder_free(decoder)
    }
  } finally {
    lib.ghostty_wasm_free(at, snapshot.length)
  }
}

// The character that each key gives on a US keyboard without Shift, for the keys that are no letter or digit.
const punctuation: Record<string, string> = { Backquote: '`', Minus: '-', Equal: '=', BracketLeft: '[', BracketRight: ']', Backslash: '\\', Semicolon: ';', Quote: "'", Comma: ',', Period: '.', Slash: '/', Space: ' ' }

/** One terminal emulator, `columns` wide and `rows` high. `answer` sends to the process what the emulator answers to a question of the process, such as the place of the cursor. */
export class Emulator {
  terminal: number
  state = make('ghostty_render_state_new')
  rowIterator = make('ghostty_render_state_row_iterator_new')
  cells = make('ghostty_render_state_row_cells_new')
  encoder = make('ghostty_key_encoder_new')
  event = make('ghostty_key_event_new')
  // What the library remembers of the mouse, such as where a drag started and how many clicks came
  // in a row, and an event of each type that it takes.
  gesture = make('ghostty_selection_gesture_new')
  gestures = {
    press: make('ghostty_selection_gesture_event_new', 0 /* PRESS */),
    release: make('ghostty_selection_gesture_event_new', 1 /* RELEASE */),
    drag: make('ghostty_selection_gesture_event_new', 2 /* DRAG */),
    tick: make('ghostty_selection_gesture_event_new', 3 /* AUTOSCROLL_TICK */),
  }
  // The row where the cursor was last drawn.
  cursorRow = -1

  /**
   * `snapshot`, when given, is the state of a terminal that libghostty-vt saved, such as the
   * one that the desktop app keeps: the emulator starts with its screen, scrollback and size, and
   * `columns` and `rows` are ignored.
   */
  constructor(public columns: number, public rows: number, answer_: (text: string) => void, snapshot?: Uint8Array) {
    this.terminal = snapshot ? restore(snapshot) : make('ghostty_terminal_new', columns, rows)
    if (snapshot) {
      lib.ghostty_terminal_get(this.terminal, 1 /* DATA_COLS */, scratch)
      lib.ghostty_terminal_get(this.terminal, 2 /* DATA_ROWS */, scratch + 2)
      this.columns = view().getUint16(scratch, true)
      this.rows = view().getUint16(scratch + 2, true)
    }
    answers.set(this.terminal, answer_)
    lib.ghostty_terminal_set(this.terminal, 2 /* OPT_WRITE_PTY */, answer)
    // The lines that left the screen take at most 32 MiB.
    view().setUint32(scratch, 32 << 20, true)
    lib.ghostty_terminal_set(this.terminal, 28 /* OPT_SCROLLBACK_MAX_BYTES */, scratch)
  }

  /** Release the memory of the emulator. */
  free() {
    answers.delete(this.terminal)
    for (const event of Object.values(this.gestures)) lib.ghostty_selection_gesture_event_free(event)
    lib.ghostty_selection_gesture_free(this.gesture, this.terminal)
    lib.ghostty_key_event_free(this.event)
    lib.ghostty_key_encoder_free(this.encoder)
    lib.ghostty_render_state_row_cells_free(this.cells)
    lib.ghostty_render_state_row_iterator_free(this.rowIterator)
    lib.ghostty_render_state_free(this.state)
    lib.ghostty_terminal_free(this.terminal)
  }

  /** Give the emulator bytes that the process printed. */
  write(output: Uint8Array) {
    const at = lib.ghostty_wasm_alloc(output.length)
    bytes(at, output.length).set(output)
    lib.ghostty_terminal_vt_write(this.terminal, at, output.length)
    lib.ghostty_wasm_free(at, output.length)
  }

  resize(columns: number, rows: number) {
    this.columns = columns
    this.rows = rows
    lib.ghostty_terminal_resize(this.terminal, columns, rows, 0, 0)
  }

  /**
   * Set the colors of a cell that has none of its own, and the first 16 colors of the palette.
   * A color is a number 0xRRGGBB. Without `palette`, the palette is the one of Ghostty.
   */
  colors(foreground: number, background: number, palette?: number[]) {
    const rgb = (at: number, color: number) => bytes(at, 3).set([color >> 16, (color >> 8) & 255, color & 255])
    rgb(scratch, foreground)
    lib.ghostty_terminal_set(this.terminal, 12 /* OPT_COLOR_FOREGROUND */, scratch)
    rgb(scratch, background)
    lib.ghostty_terminal_set(this.terminal, 13 /* OPT_COLOR_BACKGROUND */, scratch)
    const all = lib.ghostty_wasm_alloc(768)
    lib.ghostty_terminal_get(this.terminal, 25 /* DATA_COLOR_PALETTE_DEFAULT */, all)
    palette?.forEach((color, index) => rgb(all + 3 * index, color))
    lib.ghostty_terminal_set(this.terminal, 15 /* OPT_COLOR_PALETTE */, palette ? all : 0)
    lib.ghostty_wasm_free(all, 768)
  }

  /** Scroll by `lines`, where a negative number goes back to older lines, or to the last line with `'bottom'`. */
  scroll(lines: number | 'bottom') {
    // A GhosttyTerminalScrollViewport: its tag, then the number of lines.
    view().setUint32(scratch, lines === 'bottom' ? 1 /* BOTTOM */ : 2 /* DELTA */, true)
    view().setBigInt64(scratch + 8, BigInt(lines === 'bottom' ? 0 : lines), true)
    lib.ghostty_terminal_scroll_viewport(this.terminal, scratch)
  }

  /** How far the screen is scrolled back: the number of lines below the screen, and whether the screen shows the oldest line that the emulator keeps. */
  scrolled(): { back: number; top: boolean } {
    // A GhosttyTerminalScrollbar: the number of lines, the first line on screen, and the number of lines on screen.
    lib.ghostty_terminal_get(this.terminal, 9 /* DATA_SCROLLBAR */, scratch)
    const [total, offset, length] = [0, 8, 16].map(at => Number(view().getBigUint64(scratch + at, true)))
    return { back: total - offset - length, top: offset === 0 }
  }

  /** The title that the program set, as shells and editors do with an escape sequence; empty before it sets one. */
  title(): string {
    // A GhosttyString: a pointer and a length.
    lib.ghostty_terminal_get(this.terminal, 12 /* DATA_TITLE */, scratch)
    const [at, length] = [view().getUint32(scratch, true), view().getUint32(scratch + 4, true)]
    return length ? new TextDecoder().decode(bytes(at, length)) : ''
  }

  /** The text that a pressed key sends to the process, which depends on what the process asked of the terminal. It is empty for a key that sends nothing, such as Shift alone. */
  key(event: KeyboardEvent): string {
    const { code, ctrlKey, altKey, shiftKey } = event
    // The character of the key without modifiers. With Alt, macOS gives another character in `event.key`.
    const base = /^Key[A-Z]$/.test(code) ? code[3].toLowerCase() : /^Digit\d$/.test(code) ? code[5] : (punctuation[code] ?? '')
    const text = ctrlKey ? '' : altKey ? (shiftKey ? base.toUpperCase() : base) : [...event.key].length === 1 ? event.key : ''
    // `KeyA` is the key A, and `ArrowUp` the key ARROW_UP.
    const name = code.replace(/^Key/, '').replace(/([a-z])([A-Z0-9])/g, '$1_$2').toUpperCase()

    lib.ghostty_key_encoder_set_from_terminal(this.encoder, this.terminal)
    lib.ghostty_key_event_set_action(this.event, event.repeat ? 2 /* REPEAT */ : 1 /* PRESS */)
    lib.ghostty_key_event_set_key(this.event, keyCodes[name] ?? 0)
    lib.ghostty_key_event_set_mods(this.event, (shiftKey ? 1 : 0) | (ctrlKey ? 2 : 0) | (altKey ? 4 : 0))
    // Shift is consumed when it changed the character, as `;` to `:`: the key then sends the character
    // itself, also to a process that asked for the modifiers of each key, as Neovim does.
    lib.ghostty_key_event_set_consumed_mods(this.event, shiftKey && text && text !== base ? 1 : 0)
    lib.ghostty_key_event_set_unshifted_codepoint(this.event, base.codePointAt(0) ?? 0)
    // The text as a GhosttyString, a pointer and a length, and after it the 128 bytes of the result with their length.
    const utf8 = new TextEncoder().encode(text)
    bytes(scratch + 8, utf8.length).set(utf8)
    view().setUint32(scratch, utf8.length ? scratch + 8 : 0, true)
    view().setUint32(scratch + 4, utf8.length, true)
    lib.ghostty_key_event_set_utf8(this.event, scratch)
    lib.ghostty_key_encoder_encode(this.encoder, this.event, scratch + 32, 128, scratch + 160)
    const sent = new TextDecoder().decode(bytes(scratch + 32, view().getUint32(scratch + 160, true)))
    // The encoder gives nothing for Ctrl with `[`, `\` or `]`, which are the control characters after Ctrl+Z.
    return sent || !ctrlKey || altKey || !'[\\]'.includes(base || '-') ? sent : String.fromCharCode(base.charCodeAt(0) & 31)
  }

  /** The text that pasting `text` sends to the process. */
  paste(text: string): string {
    // A GhosttyTerminalModeConfig: mode 2004 is on when the process asked for a mark around pasted text.
    view().setUint32(scratch, 2004, true)
    lib.ghostty_terminal_get(this.terminal, 37 /* DATA_MODE */, scratch)
    const bracketed = view().getUint8(scratch + 2)
    const utf8 = new TextEncoder().encode(text)
    const size = 2 * utf8.length + 16
    const at = lib.ghostty_wasm_alloc(size)
    bytes(at, utf8.length).set(utf8)
    lib.ghostty_paste_encode(at, utf8.length, bracketed, at + utf8.length, size - utf8.length, scratch)
    const sent = new TextDecoder().decode(bytes(at + utf8.length, view().getUint32(scratch, true)))
    lib.ghostty_wasm_free(at, size)
    return sent
  }

  /**
   * Change the selection as the mouse does at the pixel `x`, `y` of the canvas: a `press` starts it,
   * a `drag` extends it, and a `release` ends it. A second press selects a word, and a third one a
   * line. Send a `tick` many times a second during a drag: with the mouse above or below the cells,
   * each one scrolls by a line. The result says whether the selection may have changed.
   */
  mouse(type: 'press' | 'drag' | 'release' | 'tick', x: number, y: number, { cellWidth, cellHeight, margin, height }: Geometry): boolean {
    const event = this.gestures[type]
    const column = Math.min(Math.max(Math.floor((x - margin) / cellWidth), 0), this.columns - 1)
    const row = Math.min(Math.max(Math.floor((y - margin) / cellHeight), 0), this.rows - 1)
    const set = (option: number, at: number) => lib.ghostty_selection_gesture_event_set(event, option, at)
    if (type === 'tick') {
      // A GhosttyPointCoordinate.
      view().setUint16(scratch, column, true)
      view().setUint32(scratch + 4, row, true)
      set(10 /* OPT_VIEWPORT */, scratch)
    } else {
      // A GhosttyPoint, its tag and its coordinate, and after it the GhosttyGridRef of its cell.
      view().setUint32(scratch, 1 /* POINT_TAG_VIEWPORT */, true)
      view().setUint16(scratch + 8, column, true)
      view().setUint32(scratch + 12, row, true)
      if (lib.ghostty_terminal_grid_ref(this.terminal, scratch, scratch + 24)) return false
      set(1 /* OPT_REF */, scratch + 24)
    }
    if (type !== 'release') {
      view().setFloat64(scratch, x, true)
      view().setFloat64(scratch + 8, y, true)
      set(2 /* OPT_POSITION */, scratch)
    }
    if (type === 'press') {
      // Presses that follow each other within half a second, on the same cell, count as one more click.
      view().setFloat64(scratch, cellWidth, true)
      set(3 /* OPT_REPEAT_DISTANCE */, scratch)
      view().setBigUint64(scratch, BigInt(Math.round(performance.now() * 1e6)), true)
      set(4 /* OPT_TIME_NS */, scratch)
      view().setBigUint64(scratch, 500_000_000n, true)
      set(5 /* OPT_REPEAT_INTERVAL_NS */, scratch)
    } else if (type !== 'release') {
      // A GhosttySelectionGestureGeometry.
      ;[this.columns, cellWidth, margin, height].forEach((value, index) => view().setUint32(scratch + 4 * index, Math.round(value), true))
      set(9 /* OPT_GEOMETRY */, scratch)
    }
    // The event gives a GhosttySelection, or nothing: after a press, or when a drag is back where it started.
    const none = lib.ghostty_selection_gesture_event(this.gesture, this.terminal, event, scratch) !== 0
    if (type === 'release' || (type === 'tick' && none)) return false
    lib.ghostty_terminal_set(this.terminal, 22 /* OPT_SELECTION */, none ? 0 : scratch)
    return true
  }

  /** Select nothing. */
  deselect() {
    lib.ghostty_terminal_set(this.terminal, 22 /* OPT_SELECTION */, 0)
  }

  /** The selected text, in which a line that the terminal wrapped is one line. It is empty without a selection. */
  selected(): string {
    if (lib.ghostty_terminal_get(this.terminal, 31 /* DATA_SELECTION */, scratch)) return ''
    const formatter = make('ghostty_formatter_terminal_new', this.terminal)
    lib.ghostty_formatter_set(formatter, 4 /* OPT_SELECTION */, scratch)
    view().setUint8(scratch, 1)
    lib.ghostty_formatter_set(formatter, 2 /* OPT_UNWRAP */, scratch)
    const failed = lib.ghostty_formatter_format_alloc(formatter, 0, scratch, scratch + 4)
    lib.ghostty_formatter_free(formatter)
    if (failed) return ''
    const [at, length] = [view().getUint32(scratch, true), view().getUint32(scratch + 4, true)]
    const text = new TextDecoder().decode(bytes(at, length))
    lib.ghostty_free(0, at, length)
    return text
  }

  /**
   * Go through the rows that changed since the last call, or through every row with `all`.
   * `row(y)` is called for each such row, and then `cell` for each of its cells that has a
   * character or a background of its own, or that is selected. A color is a number 0xRRGGBB, or -1 for the color
   * of a cell without one. The result is the cursor, when the screen shows it.
   */
  draw(all: boolean, row: (y: number) => void, cell: (x: number, y: number, text: string, foreground: number, background: number, style: number, selected: boolean) => void): Cursor | undefined {
    lib.ghostty_render_state_update(this.state, this.terminal)
    lib.ghostty_render_state_get(this.state, 3 /* DATA_DIRTY */, scratch)
    all ||= view().getUint32(scratch, true) === 2 /* DIRTY_FULL */
    // A GhosttyRenderStateCursor, which starts with its size.
    view().setUint32(scratch, 20, true)
    lib.ghostty_render_state_get(this.state, 18 /* DATA_CURSOR */, scratch)
    const shown = view().getUint8(scratch + 4) && view().getUint8(scratch + 11)
    const cursor = shown ? { x: view().getUint16(scratch + 6, true), y: view().getUint16(scratch + 8, true), bar: view().getUint32(scratch + 16, true) === 0 } : undefined

    const color = (key: number, at: number) => {
      if (lib.ghostty_render_state_row_cells_get(this.cells, key, at)) return -1
      const data = view()
      return (data.getUint8(at) << 16) | (data.getUint8(at + 1) << 8) | data.getUint8(at + 2)
    }
    view().setUint32(scratch, this.rowIterator, true)
    lib.ghostty_render_state_get(this.state, 4 /* DATA_ROW_ITERATOR */, scratch)
    for (let y = 0; lib.ghostty_render_state_row_iterator_next(this.rowIterator); y++) {
      // A row is drawn again when it changed, and when the cursor left it or entered it.
      lib.ghostty_render_state_row_get(this.rowIterator, 1 /* ROW_DATA_DIRTY */, scratch)
      if (!all && !view().getUint8(scratch) && y !== this.cursorRow && y !== cursor?.y) continue
      row(y)
      // A GhosttyRenderStateRowSelection, which starts with its size: the first and the last selected column of the row.
      view().setUint32(scratch, 8, true)
      const [from, to] = lib.ghostty_render_state_row_get(this.rowIterator, 4 /* ROW_DATA_SELECTION */, scratch) ? [0, -1] : [view().getUint16(scratch + 4, true), view().getUint16(scratch + 6, true)]
      view().setUint32(scratch, this.cells, true)
      lib.ghostty_render_state_row_get(this.rowIterator, 3 /* ROW_DATA_CELLS */, scratch)
      for (let x = 0; lib.ghostty_render_state_row_cells_next(this.cells); x++) {
        lib.ghostty_render_state_row_cells_get(this.cells, 3 /* CELLS_DATA_GRAPHEMES_LEN */, scratch)
        const length = view().getUint32(scratch, true)
        const background = color(5 /* CELLS_DATA_BG_COLOR */, scratch)
        const selected = x >= from && x <= to
        if (!length && background < 0 && !selected) continue
        // A GhosttyStyle, whose flags are at the byte 12.
        lib.ghostty_render_state_row_cells_get(this.cells, 2 /* CELLS_DATA_STYLE */, scratch + 16)
        const style = view().getUint16(scratch + 28, true)
        // A GhosttyCodepointBuffer: the place of 16 code points, their capacity, and their number.
        view().setUint32(scratch + 32, scratch + 48, true)
        view().setUint32(scratch + 36, 16, true)
        lib.ghostty_render_state_row_cells_get(this.cells, 4 /* CELLS_DATA_GRAPHEMES_BUF */, scratch + 32)
        let text = ''
        for (let index = 0; index < Math.min(length, 16); index++) text += String.fromCodePoint(view().getUint32(scratch + 48 + 4 * index, true))
        cell(x, y, text, color(6 /* CELLS_DATA_FG_COLOR */, scratch + 4), background, style, selected)
      }
    }
    lib.ghostty_render_state_clean(this.state)
    this.cursorRow = cursor?.y ?? -1
    return cursor
  }
}
