// Commands and key bindings. A command is a named function; keys, the command palette and
// agents run commands by name.
// TODO: commands and key bindings will be declared in the project and reloaded while the client
// runs. Both tables are read at each use, so replacing their entries takes effect at once.
// TODO: commands that run in the host, and agents that run commands through the runtime interface.

import { pick } from './picker'

/** A command: `title` is the text shown in the command palette. */
export type Command = { title: string; run: () => void }

/** Every command, by name, for example `window.split-right`. */
export const commands = new Map<string, Command>()

// The modifier of undo and redo: Cmd on a Mac, Ctrl elsewhere.
const mod = /Mac/.test(navigator.userAgent) ? 'Cmd' : 'Ctrl'

/** The key bindings: the name of the command that each key runs. `Alt+Shift+H` is a key. */
export const keys = new Map<string, string>(
  Object.entries({
    'Alt+P': 'palette.open',
    [`${mod}+Z`]: 'window.undo',
    [`${mod}+Shift+Z`]: 'window.redo',
    'Alt+O': 'window.open-view',
    'Alt+V': 'window.split-right',
    'Alt+S': 'window.split-down',
    'Alt+Q': 'window.close',
    'Alt+Z': 'window.zoom',
    'Alt+N': 'window.rename',
    'Alt+T': 'terminal.new',
    'Alt+R': 'repl.new',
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
  }),
)

/** Run the command `name`. */
export function run(name: string) {
  commands.get(name)?.run()
}

/** The first key that runs the command `name`. */
export function keyOf(name: string): string | undefined {
  for (const [key, command] of keys) if (command === name) return key
}

/** The key of a keyboard event, as the key bindings write it: the modifiers, then the key by its place on the keyboard. */
export function keyName(event: KeyboardEvent): string {
  const key = event.code.replace(/^(Key|Digit|Arrow)/, '')
  return [event.ctrlKey && 'Ctrl', event.altKey && 'Alt', event.metaKey && 'Cmd', event.shiftKey && 'Shift', key].filter(Boolean).join('+')
}

// The command palette lists every command with its key.
commands.set('palette.open', {
  title: 'Commands',
  run: () => pick('Command', [...commands].map(([name, command]) => ({ label: command.title, detail: name, hint: keyOf(name), value: name })), run),
})

// A key with a binding runs its command. The picker takes every key while it is open, and a key
// that a window took runs nothing, as Ctrl+Z in a terminal. A text field keeps the keys without
// Alt, as Cmd+Z, which undoes typing there.
document.addEventListener('keydown', event => {
  const name = keys.get(keyName(event))
  if (!name || document.querySelector('db-picker') || event.defaultPrevented) return
  if (!event.altKey && (event.target as HTMLElement).closest?.('input')) return
  event.preventDefault()
  run(name)
})
