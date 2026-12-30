// Themes: how the web client looks. `theme.css` lists every part of the look, such as `--accent`, the color of links and
// buttons, and `--gap`, the space between two windows, each with the value that it has without a theme. A theme is a JSON
// file with other values for some of these parts:
//
//     themes/paper.json                              what changes
//     { "background": "#fbf6e9",                     the windows, and the bars, lines and dim texts, whose colors
//       "text": "#3b3226",                           theme.css mixes from these two
//       "gap": "10px" }                              the space between the windows
//
// A value is anything that CSS allows for that part, such as `light-dark(#ffffff, #15161a)` for a color in the light and in the
// dark appearance, or `var(--accent)` for the value of another part. The name `color-scheme` keeps one appearance, `light` or
// `dark`, whatever the system has.
//
// The web client brings the themes in its folder `themes`. A project adds its own in the folder `themes` next to its
// `databrowser.toml`, and a file with the name of an existing theme takes its place. The workspace keeps the name of the chosen
// theme as a setting of this client, and each window follows both the setting and the file:
//
//     client/DataBrowserLive/theme    "paper"         ─┐
//     file/themes/paper.json          saved again     ─┴─▶ the variables of theme.css get the values of the file

import { commands, tell } from './commands'
import { pick } from './picker'
import { whole, type Reply, type Runtime } from './runtime'

type Theme = Record<string, string>

/** The event that `window` gets when the look changes, through a theme or the appearance of the system. A canvas has to draw again then. */
export const LOOK_CHANGED = 'db-look-changed'

const THEME = 'client/DataBrowserLive/theme'
const DEFAULT = 'shadow'

// The themes by name: those of the web client, and those of the project, which come first.
const builtin = new Map(Object.entries(import.meta.glob<Theme>('../themes/*.json', { eager: true, import: 'default' })).map(([path, theme]) => [nameOf(path), theme]))
const own = new Map<string, Theme>()

function nameOf(path: string) {
  return path.split('/').at(-1)!.replace(/\.json$/, '')
}

const changed = () => window.dispatchEvent(new Event(LOOK_CHANGED))
matchMedia('(prefers-color-scheme: dark)').addEventListener('change', changed)

/** Give the web client the look of the theme `name`. */
function show(name: string) {
  const { style } = document.documentElement
  for (const property of [...style]) if (used.delete(property)) style.removeProperty(property)
  const known = getComputedStyle(document.documentElement)
  for (const [part, value] of Object.entries(own.get(name) ?? builtin.get(name) ?? {})) {
    const property = part === 'color-scheme' ? part : `--${part}`
    if (!known.getPropertyValue(property)) {
      tell(`'${part}' in the theme ${name} is no part of the look`, true)
      continue
    }
    style.setProperty(property, value)
    used.add(property)
  }
  changed()
}
// The properties that the shown theme set. The root element has others, which are not from a theme.
const used = new Set<string>()

/** Follow the theme that the workspace holds, and the themes of the project. */
export function followThemes(rt: Runtime) {
  let chosen = DEFAULT
  rt.subscribe(THEME, async () => {
    const text = await rt.read(THEME).then(whole, () => undefined)
    chosen = typeof text === 'string' ? JSON.parse(text) : DEFAULT
    show(chosen)
  })

  const files = new Map<string, () => void>()
  rt.subscribe('file/themes/', async () => {
    const reply = (await rt.read('file/themes/').catch(() => undefined)) as (Reply & { kind: 'array' }) | undefined
    const present = new Set(Array.from(reply?.values ?? [], String).filter(file => file.endsWith('.json')))
    for (const [file, stop] of files) {
      if (present.has(file)) continue
      stop()
      files.delete(file)
      own.delete(nameOf(file))
      if (nameOf(file) === chosen) show(chosen)
    }
    for (const file of present) {
      if (files.has(file)) continue
      files.set(file, rt.subscribe(`file/themes/${file}`, async () => {
        const reply = await rt.read(`file/themes/${file}`)
        if (reply.kind !== 'text' || !reply.text) return
        try {
          own.set(nameOf(file), JSON.parse(reply.text))
        } catch (error) {
          return tell(`themes/${file}: ${(error as Error).message}`, true)
        }
        if (nameOf(file) === chosen) show(chosen)
      }))
    }
  })

  // While the user goes through the list, the windows show each theme.
  commands.set('theme.choose', {
    title: 'Choose theme',
    run: () => {
      const names = [...new Set([...builtin.keys(), ...own.keys()])].sort()
      const choices = names.map(name => ({ label: name, hint: name === chosen ? 'current' : undefined, value: name }))
      pick('Theme', choices, name => rt.write(THEME, name), name => show(name ?? chosen), chosen)
    },
  })
}
