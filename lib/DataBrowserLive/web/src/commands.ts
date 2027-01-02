// Commands and keys. A command is a named function; keys, the command palette and the buttons run
// commands by name. The shell and the renderers add the commands of this client to `commands`, and
// the project has commands of its own, which run in Julia:
//
//     key ──▶ `keys` ──▶ name of a command ──▶ `commands`: a function of this client
//                                         └──▶ the host: `command.run`, a function of the project
//
// The keys are the defaults below, changed by the setting `keys` of this client, which the workspace
// saves in `databrowser.toml`:
//
//     [<project name>.clients.DataBrowserLive.keys]
//     "Alt+G" = "tag-good"           # a key for a command of the project
//     "Ctrl+K Z" = "window.zoom"     # a chord: Ctrl+K, then Z
//     "Alt+Z" = ""                   # Alt+Z runs nothing
//
// TODO: a command that takes arguments, such as a number, which a key could give.
// TODO: agents that run the commands of this client.

import { pick } from './picker'
import { whole, type Runtime } from './runtime'

/**
 * A command: `title` is the text shown in the command palette. While the user types in a text field, a key runs only a command
 * that is `whileTyping`. The text field gets all other keys, such as Alt+Left, which on a Mac moves the cursor by a word.
 */
export type Command = { title: string; run: () => void; whileTyping?: boolean }

/** Every command of this client, by name, for example `window.split-right`. */
export const commands = new Map<string, Command>()

const DEFAULTS: Record<string, string> = {
  'Alt+P': 'palette.open',
  'Mod+,': 'settings.open',
  'Mod+Z': 'window.undo',
  'Mod+Shift+Z': 'window.redo',
  'Alt+O': 'window.open-view',
  'Alt+V': 'window.split-right',
  'Alt+S': 'window.split-down',
  'Alt+Q': 'window.close',
  'Alt+Z': 'window.zoom',
  'Alt+N': 'window.rename',
  'Alt+T': 'terminal.new',
  'Alt+R': 'repl.new',
  'Alt+C': 'metadata.columns',
  'Alt+H': 'window.focus-left',
  'Alt+J': 'window.focus-down',
  'Alt+K': 'window.focus-up',
  'Alt+L': 'window.focus-right',
  'Alt+Left': 'window.focus-left',
  'Alt+Down': 'window.focus-down',
  'Alt+Up': 'window.focus-up',
  'Alt+Right': 'window.focus-right',
  'Alt+Shift+H': 'window.swap-left',
  'Alt+Shift+J': 'window.swap-down',
  'Alt+Shift+K': 'window.swap-up',
  'Alt+Shift+L': 'window.swap-right',
  'Alt+Shift+Left': 'window.swap-left',
  'Alt+Shift+Down': 'window.swap-down',
  'Alt+Shift+Up': 'window.swap-up',
  'Alt+Shift+Right': 'window.swap-right',
  'Ctrl+Alt+H': 'window.resize-left',
  'Ctrl+Alt+J': 'window.resize-down',
  'Ctrl+Alt+K': 'window.resize-up',
  'Ctrl+Alt+L': 'window.resize-right',
  'Ctrl+Alt+Left': 'window.resize-left',
  'Ctrl+Alt+Down': 'window.resize-down',
  'Ctrl+Alt+Up': 'window.resize-up',
  'Ctrl+Alt+Right': 'window.resize-right',
}

// The modifiers, in the order in which a key names them, and their other spellings. `Mod` is Cmd on a
// Mac and Ctrl elsewhere.
const MODIFIERS = ['Ctrl', 'Alt', 'Cmd', 'Shift']
const SPELLINGS: Record<string, string> = {
  ctrl: 'Ctrl', control: 'Ctrl', alt: 'Alt', option: 'Alt', cmd: 'Cmd', meta: 'Cmd', shift: 'Shift',
  mod: /Mac/.test(navigator.userAgent) ? 'Cmd' : 'Ctrl',
}
// The keys with a sign, by the names that the browser gives to their places on the keyboard.
const SIGNS: Record<string, string> = {
  ',': 'Comma', '.': 'Period', '/': 'Slash', ';': 'Semicolon', "'": 'Quote', '[': 'BracketLeft', ']': 'BracketRight',
  '\\': 'Backslash', '`': 'Backquote', '-': 'Minus', '=': 'Equal',
}

/**
 * The key or the chord `text` in the one form that `keys` holds: `shift+alt+h` is `Alt+Shift+H`, and
 * the keys of a chord are separated by a space. `undefined` for a text that is no key.
 */
export function chord(text: string): string | undefined {
  const pressed = text.trim().split(/\s+/).map(one => {
    const words = one.split('+')
    const key = words.pop()!
    const held = words.map(word => SPELLINGS[word.toLowerCase()])
    if (!key || held.includes(undefined as never)) return
    return [...MODIFIERS.filter(name => held.includes(name)), SIGNS[key] ?? key[0].toUpperCase() + key.slice(1)].join('+')
  })
  return pressed.includes(undefined) ? undefined : pressed.join(' ')
}

/** The keys: the name of the command that each key or chord runs. */
export const keys = new Map<string, string>()

// The setting `keys`, as the workspace holds it, and the keys that start a chord.
let changes: Record<string, string> = {}
const starts = new Set<string>()

function bind(setting: unknown) {
  changes = setting && typeof setting === 'object' ? { ...(setting as Record<string, string>) } : {}
  keys.clear()
  starts.clear()
  const wrong: string[] = []
  for (const [text, name] of [...Object.entries(DEFAULTS), ...Object.entries(changes)]) {
    const key = chord(text)
    if (!key || typeof name !== 'string') wrong.push(text)
    else if (name) keys.set(key, name)
    else keys.delete(key)
  }
  for (const key of keys.keys()) {
    const pressed = key.split(' ')
    for (let n = 1; n < pressed.length; n++) starts.add(pressed.slice(0, n).join(' '))
  }
  if (wrong.length) tell(`Failed to read these keys of databrowser.toml: ${wrong.join(', ')}`, true)
}

/** The text beside the status of the workspace: the keys of a chord pressed so far, the command that runs, or why one failed. */
export const notice = document.createElement('span')
notice.className = 'notice'
/** Show `text` there. */
export function tell(text: string, failed = false) {
  notice.textContent = notice.title = text
  notice.classList.toggle('failed', failed)
}
bind({})

// The address of the keys in the workspace: a setting of the client DataBrowserLive.
const KEYS = 'clients/DataBrowserLive/keys'

// The commands of the project, as the host lists them, and the function that runs one of them.
let hosted: { name: string; title: string }[] = []
let ask: (name: string) => Promise<unknown> = async () => {}
let save: (changes: Record<string, string>) => Promise<string | undefined> = async () => undefined

/**
 * Follow the keys and the commands of the project in the workspace. `focused` gives the id of the
 * view in the focused window, on which a command of the project runs, and `changed` is called when
 * the keys change.
 */
export function followProject(rt: Runtime, focused: () => string | undefined, changed: () => void) {
  ask = name => rt.request('commands', 'command.run', { name, view: focused() })
  save = setting => rt.write(KEYS, setting)
  rt.subscribe(KEYS, async () => {
    const text = await rt.read(KEYS).then(whole)
    bind(typeof text === 'string' ? JSON.parse(text) : {})
    changed()
  })
  rt.subscribe('commands', async () => {
    const reply = await rt.read('commands')
    hosted = reply.kind === 'table' ? reply.table.toArray().map(row => ({ name: String(row.name), title: String(row.title) })) : []
  })
}

/** Run the command `name`, of this client or of the project. */
export function run(name: string) {
  tell('')
  const own = commands.get(name)
  if (own) return own.run()
  const title = hosted.find(command => command.name === name)?.title ?? name
  // A slow command shows its title until it ends, unless another message took its place.
  tell(`${title} …`)
  ask(name).then(
    () => notice.textContent === `${title} …` && tell(''),
    error => tell(`${title}: ${error.message}`, true),
  )
}

/** The first key that runs the command `name`. */
export function keyOf(name: string): string | undefined {
  for (const [key, command] of keys) if (command === name) return key
}

/** The key of a keyboard event, as `keys` holds it: the modifiers, then the key by its place on the keyboard. */
export function keyName(event: KeyboardEvent): string {
  const key = event.code.replace(/^(Key|Digit|Arrow)/, '')
  return [event.ctrlKey && 'Ctrl', event.altKey && 'Alt', event.metaKey && 'Cmd', event.shiftKey && 'Shift', key].filter(Boolean).join('+')
}
const modifier = (event: KeyboardEvent) => ['Control', 'Alt', 'Meta', 'Shift', 'AltGraph', 'CapsLock'].includes(event.key)

/** Whether `event` runs a command or starts a chord. */
export const bound = (event: KeyboardEvent) => keys.has(keyName(event)) || starts.has(keyName(event))

// Every command with its key, for the picker. A command of the client hides one of the project with its name.
const choices = () =>
  [...[...commands].map(([name, { title }]) => ({ name, title })), ...hosted.filter(({ name }) => !commands.has(name))]
    .map(({ name, title }) => ({ label: title, detail: name, hint: keyOf(name), value: name }))

commands.set('palette.open', { title: 'Commands', run: () => pick('Command', choices(), run), whileTyping: true })
commands.set('keys.change', { title: 'Change keys', run: () => pick('Command whose keys to change', choices(), change) })

// The keys pressed together, such as `Ctrl+K`, each drawn as a key of the keyboard.
function caps(key: string): HTMLElement {
  const group = document.createElement('span')
  group.append(...key.split('+').map(text => Object.assign(document.createElement('kbd'), { textContent: text })))
  return group
}

// Ask for the keys of the command `name`, and save them in the workspace in place of the keys that
// it had. Without any key pressed, the command loses its keys.
function change(name: string) {
  const before = document.activeElement as HTMLElement | null
  // The picker takes the keyboard while it is on screen, so this panel is one too.
  const panel = document.createElement('db-picker')
  panel.innerHTML = `<div class="keys" tabindex="-1">
    <header></header>
    <div class="pressed"></div>
    <ul></ul>
    <footer>
      <button><kbd>Enter</kbd> <span></span></button>
      <button><kbd>Backspace</kbd> Clear</button>
      <button><kbd>Esc</kbd> Cancel</button>
    </footer>
  </div>`
  const box = panel.firstElementChild as HTMLElement
  const [header, shown, conflicts, footer] = [...box.children] as HTMLElement[]
  const [enter, backspace, escape] = [...footer.children] as HTMLElement[]
  const titleOf = (name: string) => choices().find(choice => choice.value === name)?.label ?? name
  header.textContent = titleOf(name)
  let pressed: string[] = []
  const draw = () => {
    const key = pressed.join(' ')
    shown.replaceChildren(...(key ? pressed.map(caps) : ['Press the new keys']))
    // What the new key stops: the same key, a key that starts this chord, or the chords that this key starts.
    const stopped = [...keys].filter(([other, command]) => key && command !== name && (other === key || other.startsWith(`${key} `) || key.startsWith(`${other} `)))
    conflicts.replaceChildren(...stopped.map(([other, command]) => {
      const item = document.createElement('li')
      item.append('Replaces ', ...other.split(' ').map(caps), ` ${titleOf(command)}`)
      return item
    }))
    enter.lastElementChild!.textContent = key ? 'Save' : 'Remove keys'
  }
  const close = () => {
    panel.remove()
    before?.focus()
  }
  const clear = () => {
    pressed = []
    draw()
  }
  const accept = () => {
    close()
    save(changed(name, pressed.join(' '))).then(refused => refused && tell(refused, true))
  }
  box.onkeydown = event => {
    event.preventDefault()
    event.stopPropagation()
    if (modifier(event) || event.repeat) return
    const key = keyName(event)
    if (key === 'Escape') return close()
    if (key === 'Backspace') return clear()
    if (key === 'Enter') return accept()
    pressed.push(key)
    draw()
  }
  // A click on a button leaves the keyboard with the panel.
  footer.onmousedown = event => event.preventDefault()
  enter.onclick = accept
  backspace.onclick = clear
  escape.onclick = close
  panel.onclick = event => event.target === panel && close()
  document.body.append(panel)
  draw()
  box.focus()
}

// The setting `keys` after the command `name` gets the key `key` alone, or no key when `key` is
// empty. It holds only what differs from the defaults: a default key that runs nothing is "".
function changed(name: string, key: string): Record<string, string> {
  const defaults = new Map(Object.entries(DEFAULTS).map(([text, command]) => [chord(text)!, command]))
  const setting = Object.fromEntries(Object.entries(changes).filter(([text]) => chord(text) !== key))
  const stop = (other: string) => {
    for (const text of Object.keys(setting)) if (chord(text) === other) delete setting[text]
    if (defaults.has(other)) setting[other] = ''
  }
  for (const [other, command] of keys) {
    const overlaps = key && (other.startsWith(`${key} `) || key.startsWith(`${other} `))
    if (other !== key && (command === name || overlaps)) stop(other)
  }
  if (key && defaults.get(key) !== name) setting[key] = name
  return setting
}

// The keys of a chord pressed so far, such as `Ctrl+K`.
let begun = ''
const cancel = () => {
  if (begun) tell('')
  begun = ''
}
// Run what `pressed` runs, or wait for the next key when it starts a chord.
function press(pressed: string) {
  begun = ''
  if (starts.has(pressed)) tell(`${(begun = pressed)} …`)
  else if (keys.has(pressed)) run(keys.get(pressed)!)
  else tell(pressed.endsWith(' Escape') ? '' : `${pressed} runs no command`)
}

// Run the command of the key. The browser repeats the event while the user holds the key. Only the commands of
// this client run again, for example to keep resizing a window: a command of the project runs once for each press.
function take(event: KeyboardEvent) {
  event.preventDefault()
  const pressed = keyName(event)
  if (!event.repeat || commands.has(keys.get(pressed) ?? '')) press(pressed)
}

// Whether the key belongs to the text field in which the user types. In a figure, WgpuMakie has a text field of the browser for this. A terminal
// decides by itself which keys it takes.
function types(event: KeyboardEvent): boolean {
  if (!(event.target as HTMLElement).matches?.('input, textarea:not(.terminal > *)')) return false
  const key = keyName(event)
  return ![...keys].some(([pressed, name]) => (pressed === key || pressed.startsWith(`${key} `)) && commands.get(name)?.whileTyping)
}

// While a chord waits for its next key, that key goes to it before any window sees it. A click, or
// another window of the system, ends the chord. A figure takes every key, so a key with a command runs it before
// the figure sees the key. The plot editor keeps the keys without Alt, such as Ctrl+Z, which takes back an edit there.
document.addEventListener(
  'keydown',
  event => {
    if (modifier(event)) return
    const at = event.target as HTMLElement
    const first = bound(event) && !types(event) && at.closest?.('.plot') && (event.altKey || !at.closest('.editor'))
    if (!begun && !first) return
    event.stopPropagation()
    if (!begun) return take(event)
    event.preventDefault()
    if (!event.repeat) press(`${begun} ${keyName(event)}`)
  },
  true,
)
document.addEventListener('pointerdown', cancel, true)
window.addEventListener('blur', cancel)

// Any other key with a command runs it. The picker takes every key while it is open, and a key
// that a window took runs nothing, as Ctrl+Z in a terminal.
document.addEventListener('keydown', event => {
  if (!bound(event) || document.querySelector('db-picker') || event.defaultPrevented) return
  if (types(event)) return
  take(event)
})
