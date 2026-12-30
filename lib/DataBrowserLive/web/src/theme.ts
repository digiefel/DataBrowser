// How the web client looks. The user chooses two things: a *theme*, which has the shapes and spaces and says which color goes where,
// and a *color scheme*, which has the colors. Each one is a JSON file that gives values to the variables of a style sheet, and leaves
// the others as they are there:
//
//     themes/line.json                               a theme gives values to the variables of appearance.css
//     { "gap": "2px", "window-radius": "0px",
//       "title-text": "var(--dim)", … }              and takes each color from the color scheme, by its name
//
//     colors/paper.json                              a color scheme gives values to the variables of colors.css,
//     { "background": "#fbf6e9", "text": "#3b3226" } which mixes the others from these
//
// Every color scheme has a value for every name of a color, so every theme works with all of them.
//
// A color can be `light-dark(#ffffff, #15161a)`, with a value for the light and one for the dark mode. The name `color-scheme` in a
// color scheme keeps one mode, `light` or `dark`, whatever the system has. The name `colors` in a theme says which color scheme it
// starts with, until the user chooses one.
//
// The web client brings the files in its folders `themes` and `colors`. A project adds its own in folders of the same names next to
// its `databrowser.toml`, and a file with the name of an existing one takes its place. The workspace keeps the two chosen names as
// settings of this client, and each window follows the settings and the files:
//
//     clients/DataBrowserLive/theme      "line"         ─┐
//     clients/DataBrowserLive/colors     "paper"        ─┼─▶ the variables get the values of the files
//     files/colors/paper.json            saved again    ─┘

import design from './appearance.css?raw'
import colors from './colors.css?raw'
import { commands, tell } from './commands'
import { pick } from './picker'
import { whole, type Reply, type Workspace } from './runtime'

type Values = Record<string, string>

/** The event that `window` gets when the theme or its colors change, or the system goes from light to dark. A canvas has to draw again then. */
export const THEME_CHANGED = 'db-theme-changed'

const changed = () => window.dispatchEvent(new Event(THEME_CHANGED))
matchMedia('(prefers-color-scheme: dark)').addEventListener('change', changed)

const nameOf = (path: string) => path.split('/').at(-1)!.replace(/\.json$/, '')

// What the user chooses. `first` is the one without a file: the values of the style sheet itself.
const choice = (folder: string, first: string, sheet: string, files: Record<string, Values>) => ({
  folder,
  first,
  builtin: new Map<string, Values>([[first, {}], ...Object.entries(files).map(([path, values]): [string, Values] => [nameOf(path), values])]),
  // The files of the project, which come before those of the web client.
  own: new Map<string, Values>(),
  names: new Set(Array.from(sheet.matchAll(/^ *(?:--)?([\w-]+):/gm), found => found[1])),
  chosen: undefined as string | undefined,
})
const theme = choice('themes', 'cards', design, import.meta.glob<Values>('../themes/*.json', { eager: true, import: 'default' }))
// `system` takes the light or the dark mode of the system.
const scheme = choice('colors', 'system', colors, import.meta.glob<Values>('../colors/*.json', { eager: true, import: 'default' }))
type Choice = typeof theme

const valuesOf = ({ own, builtin }: Choice, name: string) => own.get(name) ?? builtin.get(name) ?? {}

// The CSS properties that the windows show, with their values.
let shown = new Map<string, string>()

/** Show the theme `themeName` in the colors `schemeName`. */
function show(themeName = theme.chosen ?? theme.first, schemeName = scheme.chosen) {
  const { colors: start, ...shapes } = valuesOf(theme, themeName)
  schemeName ??= start ?? scheme.first
  const values = new Map<string, string>()
  for (const [of, name, parts] of [[theme, themeName, shapes], [scheme, schemeName, valuesOf(scheme, schemeName)]] as const) {
    for (const [part, value] of Object.entries(parts)) {
      if (of.names.has(part)) values.set(part === 'color-scheme' ? part : `--${part}`, value)
      else tell(`${of.folder}/${name}.json has an unknown name '${part}'`, true)
    }
  }
  if (JSON.stringify([...values]) === JSON.stringify([...shown])) return
  // The browser works out the styles of the whole web client once, after the last value. Reading a style in between would make it
  // do so for each value.
  const { style } = document.documentElement
  for (const property of shown.keys()) style.removeProperty(property)
  for (const [property, value] of values) style.setProperty(property, value)
  shown = values
  changed()
}

/** Follow the theme and the color scheme that the workspace holds, and the files of the project. */
export function followTheme(ws: Workspace) {
  const offer = (of: Choice, setting: string, title: string, label: string, preview: (name?: string) => void, current: () => string) => {
    const address = `clients/DataBrowserLive/${setting}`
    ws.subscribe(address, async () => {
      const text = await ws.read(address).then(whole, () => undefined)
      of.chosen = (typeof text === 'string' && JSON.parse(text)) || undefined
      show()
    })
    followFiles(ws, `files/${of.folder}/`, of.own)
    // While the user goes through the list, the windows show each one.
    commands.set(`${setting}.choose`, {
      title,
      run: () => {
        const now = current()
        const names = [of.first, ...[...new Set([...of.builtin.keys(), ...of.own.keys()])].filter(name => name !== of.first).sort()]
        const choose = (name: string) => {
          // The windows keep it before the workspace has answered.
          of.chosen = name
          show()
          ws.write(address, name)
        }
        pick(label, names.map(name => ({ label: name, hint: name === now ? 'current' : undefined, value: name })), choose, preview, [now])
      },
    })
  }
  const themeNow = () => theme.chosen ?? theme.first
  offer(theme, 'theme', 'Choose theme', 'Theme', name => show(name), themeNow)
  offer(scheme, 'colors', 'Choose color scheme', 'Color scheme', name => show(undefined, name), () => scheme.chosen ?? valuesOf(theme, themeNow()).colors ?? scheme.first)
}

/** Keep the values of each JSON file in `folder` in `files`, by the name of the file. */
function followFiles(ws: Workspace, folder: string, files: Map<string, Values>) {
  const followed = new Map<string, () => void>()
  ws.subscribe(folder, async () => {
    const reply = (await ws.read(folder).catch(() => undefined)) as (Reply & { kind: 'array' }) | undefined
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
      followed.set(file, ws.subscribe(folder + file, async () => {
        const reply = await ws.read(folder + file)
        if (reply.kind !== 'text' || !reply.text) return
        try {
          files.set(nameOf(file), JSON.parse(reply.text))
        } catch (error) {
          return tell(`${folder.slice('files/'.length)}${file}: ${(error as Error).message}`, true)
        }
        show()
      }))
    }
  })
}
