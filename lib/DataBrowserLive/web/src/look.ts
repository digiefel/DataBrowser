// How the web client looks. Two choices make it, each a JSON file, and every look goes with every theme:
//
//     looks/line.json                                a look: the shapes and spaces, designed together, with a
//     { "gap": "2px", "window-radius": "0px",        value for every part that look.css lists
//       "edge": "0px", … }
//
//     themes/paper.json                              a color theme: values for some of the colors that theme.css lists,
//     { "background": "#fbf6e9",                     which mixes the others from them
//       "text": "#3b3226" }
//
// A value is anything that CSS allows for that part, such as `light-dark(#ffffff, #15161a)` for a color in the light and in the
// dark appearance, or `var(--accent)` for a color of the theme. In a theme, the name `color-scheme` keeps one appearance, `light`
// or `dark`, whatever the system has. In a look, the name `theme` says which theme it has until the user chooses one.
//
// The web client brings the files in its folders `looks` and `themes`. A project adds its own in the folders of the same names
// next to its `databrowser.toml`, and a file with the name of an existing one takes its place. The workspace keeps the two chosen
// names as settings of this client, and each window follows the settings and the files:
//
//     client/DataBrowserLive/look     "line"          ─┐
//     client/DataBrowserLive/theme    "paper"          ├─▶ the variables of look.css and theme.css get the values of the files
//     file/themes/paper.json          saved again     ─┘

import { commands, tell } from './commands'
import lookParts from './look.css?raw'
import { pick } from './picker'
import { whole, type Reply, type Runtime } from './runtime'

type Values = Record<string, string>

/** The event that `window` gets when the look or its colors change, also through the appearance of the system. A canvas has to draw again then. */
export const LOOK_CHANGED = 'db-look-changed'

const changed = () => window.dispatchEvent(new Event(LOOK_CHANGED))
matchMedia('(prefers-color-scheme: dark)').addEventListener('change', changed)

const nameOf = (path: string) => path.split('/').at(-1)!.replace(/\.json$/, '')
const byName = (files: Record<string, Values>) => new Map(Object.entries(files).map(([path, values]) => [nameOf(path), values]))

/** The files of one kind: those of the web client, those of the project, which come first, and the name that the user chose. */
class Files {
  own = new Map<string, Values>()
  chosen?: string
  constructor(public word: 'look' | 'theme', public builtin: Map<string, Values>) {}
  get(name: string) {
    return this.own.get(name) ?? this.builtin.get(name) ?? {}
  }
}

// `cards` and `system` are the values in look.css and theme.css themselves. Each color in theme.css has a value for the light and one
// for the dark appearance: `system` takes the one of the system, and the files `light` and `dark` always the same one.
const looks = new Files('look', byName({ cards: {}, ...import.meta.glob<Values>('../looks/*.json', { eager: true, import: 'default' }) }))
const themes = new Files('theme', byName({ system: {}, ...import.meta.glob<Values>('../themes/*.json', { eager: true, import: 'default' }) }))
const shapes = new Set(Array.from(lookParts.matchAll(/^ *--([\w-]+):/gm), found => found[1]))

const lookName = () => looks.chosen ?? 'cards'
const themeName = (look = lookName()) => themes.chosen ?? looks.get(look).theme ?? 'system'

/** Give the web client the shapes of `look` and the colors of `theme`. */
function show(look = lookName(), theme = themeName(look)) {
  const { style } = document.documentElement
  for (const property of used) style.removeProperty(property)
  used.clear()
  const known = getComputedStyle(document.documentElement)
  const set = (part: string, value: string, fits: boolean, file: string) => {
    const property = part === 'color-scheme' ? part : `--${part}`
    if (!fits || !known.getPropertyValue(property)) return tell(`${file} has an unknown part '${part}'`, true)
    style.setProperty(property, value)
    used.add(property)
  }
  const { theme: _, ...parts } = looks.get(look)
  for (const [part, value] of Object.entries(parts)) set(part, value, shapes.has(part), `The look ${look}`)
  for (const [part, value] of Object.entries(themes.get(theme))) set(part, value, !shapes.has(part), `The theme ${theme}`)
  changed()
}
// The properties that the shown look and theme set. The root element has others, which are not from them.
const used = new Set<string>()

/** Follow the look and the theme that the workspace holds, and the files of the project. */
export function followLook(rt: Runtime) {
  follow(rt, looks, name => show(name))
  follow(rt, themes, name => show(lookName(), name))
}

/** Follow the files of one kind and the setting with the chosen name. `preview` shows one of them. */
function follow(rt: Runtime, files: Files, preview: (name?: string) => void) {
  const { word, own, builtin } = files
  const setting = `client/DataBrowserLive/${word}`
  const folder = `file/${word}s/`
  rt.subscribe(setting, async () => {
    const text = await rt.read(setting).then(whole, () => undefined)
    files.chosen = typeof text === 'string' ? JSON.parse(text) : undefined
    show()
  })

  const followed = new Map<string, () => void>()
  rt.subscribe(folder, async () => {
    const reply = (await rt.read(folder).catch(() => undefined)) as (Reply & { kind: 'array' }) | undefined
    const present = new Set(Array.from(reply?.values ?? [], String).filter(file => file.endsWith('.json')))
    for (const [file, stop] of followed) {
      if (present.has(file)) continue
      stop()
      followed.delete(file)
      own.delete(nameOf(file))
      show()
    }
    for (const file of present) {
      if (followed.has(file)) continue
      followed.set(file, rt.subscribe(folder + file, async () => {
        const reply = await rt.read(folder + file)
        if (reply.kind !== 'text' || !reply.text) return
        try {
          own.set(nameOf(file), JSON.parse(reply.text))
        } catch (error) {
          return tell(`${word}s/${file}: ${(error as Error).message}`, true)
        }
        show()
      }))
    }
  })

  // While the user goes through the list, the windows show each one.
  commands.set(`${word}.choose`, {
    title: `Choose ${word}`,
    run: () => {
      const current = word === 'look' ? lookName() : themeName()
      const names = [...new Set([...builtin.keys(), ...own.keys()])].sort()
      const choices = names.map(name => ({ label: name, hint: name === current ? 'current' : undefined, value: name }))
      pick(word === 'look' ? 'Look' : 'Theme', choices, name => rt.write(setting, name), name => preview(name), current)
    },
  })
}
