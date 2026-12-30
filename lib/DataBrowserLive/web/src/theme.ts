// The theme says how the web client looks. It has two parts, each a JSON file, and every appearance goes with all colors:
//
//     themes/appearance/line.json                    the appearance: the shapes and spaces, designed together, with
//     { "gap": "2px", "window-radius": "0px",        a value for every part that appearance.css lists
//       "edge": "0px", … }
//
//     themes/colors/paper.json                       the colors: values for some of the colors that colors.css lists,
//     { "background": "#fbf6e9",                     which mixes the others from them
//       "text": "#3b3226" }
//
// A value is anything that CSS allows for that part, such as `light-dark(#ffffff, #15161a)` for a color in the light and in the
// dark mode, or `var(--accent)` for one of the colors. In a file of colors, the name `color-scheme` keeps one mode, `light` or
// `dark`, whatever the system has. In an appearance, the name `colors` says which colors it has until the user chooses others.
//
// The web client brings the files in its folder `themes`. A project adds its own in a folder of the same name next to its
// `databrowser.toml`, and a file with the name of an existing one takes its place. The workspace keeps the two chosen names as a
// setting of this client, and each window follows the setting and the files:
//
//     client/DataBrowserLive/theme      { "appearance": "line", "colors": "paper" }  ─┐
//     file/themes/colors/paper.json     saved again                                  ─┴─▶ the variables of appearance.css and
//                                                                                         colors.css get the values of the files

import partsOfAppearance from './appearance.css?raw'
import { commands, tell } from './commands'
import { pick } from './picker'
import { whole, type Reply, type Runtime } from './runtime'

type Values = Record<string, string>
type Theme = { appearance: string; colors: string }

/** The event that `window` gets when the theme changes, or the system goes from light to dark. A canvas has to draw again then. */
export const THEME_CHANGED = 'db-theme-changed'

const THEME = 'client/DataBrowserLive/theme'

const changed = () => window.dispatchEvent(new Event(THEME_CHANGED))
matchMedia('(prefers-color-scheme: dark)').addEventListener('change', changed)

const nameOf = (path: string) => path.split('/').at(-1)!.replace(/\.json$/, '')
const byName = (files: Record<string, Values>) => new Map(Object.entries(files).map(([path, values]) => [nameOf(path), values]))

// The files of each part by name: those of the web client, and those of the project, which come first. `cards` and `system` are the
// values in appearance.css and colors.css themselves. Each color there has a value for the light and one for the dark mode: `system`
// takes the mode of the system, and the files `light` and `dark` always the same one.
const builtin = {
  appearance: byName({ cards: {}, ...import.meta.glob<Values>('../themes/appearance/*.json', { eager: true, import: 'default' }) }),
  colors: byName({ system: {}, ...import.meta.glob<Values>('../themes/colors/*.json', { eager: true, import: 'default' }) }),
}
const own = { appearance: new Map<string, Values>(), colors: new Map<string, Values>() }
const PARTS = ['appearance', 'colors'] as const
const valuesOf = (part: keyof Theme, name: string) => own[part].get(name) ?? builtin[part].get(name) ?? {}
const shapes = new Set(Array.from(partsOfAppearance.matchAll(/^ *--([\w-]+):/gm), found => found[1]))

// What the user chose.
let chosen: Partial<Theme> = {}

/** The whole theme for the choices of the user, which can lack a part. */
function complete({ appearance = 'cards', colors }: Partial<Theme>): Theme {
  return { appearance, colors: colors ?? valuesOf('appearance', appearance).colors ?? 'system' }
}

/** Give the web client the theme for `choices`. */
function show(choices = chosen) {
  const theme = complete(choices)
  const { style } = document.documentElement
  for (const property of used) style.removeProperty(property)
  used.clear()
  const known = getComputedStyle(document.documentElement)
  for (const part of PARTS) {
    for (const [name, value] of Object.entries(valuesOf(part, theme[part]))) {
      if (part === 'appearance' && name === 'colors') continue
      const property = name === 'color-scheme' ? name : `--${name}`
      if (shapes.has(name) !== (part === 'appearance') || !known.getPropertyValue(property)) {
        tell(`themes/${part}/${theme[part]}.json has an unknown name '${name}'`, true)
        continue
      }
      style.setProperty(property, value)
      used.add(property)
    }
  }
  changed()
}
// The properties that the shown theme set. The root element has others, which are not from a theme.
const used = new Set<string>()

/** Follow the theme that the workspace holds, and the files of the project. */
export function followTheme(rt: Runtime) {
  rt.subscribe(THEME, async () => {
    const text = await rt.read(THEME).then(whole, () => undefined)
    chosen = (typeof text === 'string' && JSON.parse(text)) || {}
    show()
  })
  for (const part of PARTS) followFiles(rt, `file/themes/${part}/`, own[part])

  // "Appearance ›" and "Colors ›" each open a list. While the user goes through one, the windows show each choice.
  commands.set('theme.choose', {
    title: 'Choose theme',
    run: () => {
      const theme = complete(chosen)
      const choices = PARTS.flatMap(part =>
        [...new Set([...builtin[part].keys(), ...own[part].keys()])].sort().map(name => ({
          label: part === 'appearance' ? 'Appearance' : 'Colors', detail: name, hint: name === theme[part] ? 'current' : undefined, value: { ...chosen, [part]: name },
        })))
      const now = choices.filter(choice => choice.hint).map(choice => choice.value)
      // The windows keep the choice at once, and the next one builds on it before the workspace has answered.
      const choose = (choice: Partial<Theme>) => {
        chosen = choice
        show()
        rt.write(THEME, choice)
      }
      pick('Theme', choices, choose, choice => show(choice), now)
    },
  })
}

/** Keep the values of each JSON file in `folder` in `files`, by the name of the file. */
function followFiles(rt: Runtime, folder: string, files: Map<string, Values>) {
  const followed = new Map<string, () => void>()
  rt.subscribe(folder, async () => {
    const reply = (await rt.read(folder).catch(() => undefined)) as (Reply & { kind: 'array' }) | undefined
    const present = new Set(Array.from(reply?.values ?? [], String).filter(file => file.endsWith('.json')))
    for (const [file, stop] of followed) {
      if (present.has(file)) continue
      stop()
      followed.delete(file)
      files.delete(nameOf(file))
      show()
    }
    for (const file of present) {
      if (followed.has(file)) continue
      followed.set(file, rt.subscribe(folder + file, async () => {
        const reply = await rt.read(folder + file)
        if (reply.kind !== 'text' || !reply.text) return
        try {
          files.set(nameOf(file), JSON.parse(reply.text))
        } catch (error) {
          return tell(`${folder.slice('file/'.length)}${file}: ${(error as Error).message}`, true)
        }
        show()
      }))
    }
  })
}
