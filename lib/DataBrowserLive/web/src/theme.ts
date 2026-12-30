// A theme says how the web client looks. It is one design: the colors, and the shapes and spaces that go with them. Each theme is a
// JSON file that gives values to the variables of appearance.css and colors.css, and leaves the others as they are there:
//
//     themes/paper.json                              only colors: colors.css mixes the others from these
//     { "background": "#fbf6e9", "text": "#3b3226" }
//
//     themes/line.json                               a design of its own, so it has a value for every part
//     { "gap": "2px", "window-radius": "0px", … }    that appearance.css lists, because they fit each other
//
// A value is anything that CSS allows for that part, such as `light-dark(#ffffff, #15161a)` for a color in the light and in the
// dark mode, or `var(--accent)` for one of the colors. The name `color-scheme` keeps one mode, `light` or `dark`, whatever the
// system has.
//
// The web client brings the files in its folder `themes`. A project adds its own in a folder of the same name next to its
// `databrowser.toml`, and a file with the name of an existing one takes its place. The workspace keeps the name of the chosen
// theme as a setting of this client, and each window follows the setting and the files:
//
//     client/DataBrowserLive/theme      "paper"        ─┐
//     file/themes/paper.json            saved again    ─┴─▶ the variables get the values of the file

import design from './appearance.css?raw'
import colors from './colors.css?raw'
import { commands, tell } from './commands'
import { pick } from './picker'
import { whole, type Reply, type Runtime } from './runtime'

type Values = Record<string, string>

/** The event that `window` gets when the theme changes, or the system goes from light to dark. A canvas has to draw again then. */
export const THEME_CHANGED = 'db-theme-changed'

const THEME = 'client/DataBrowserLive/theme'
// The theme without a file: the values of appearance.css and colors.css themselves, in the light or dark mode of the system.
const FIRST = 'system'

const changed = () => window.dispatchEvent(new Event(THEME_CHANGED))
matchMedia('(prefers-color-scheme: dark)').addEventListener('change', changed)

const nameOf = (path: string) => path.split('/').at(-1)!.replace(/\.json$/, '')
// The themes by name: those of the web client, and those of the project, which come first.
const builtin = new Map<string, Values>([[FIRST, {}], ...Object.entries(import.meta.glob<Values>('../themes/*.json', { eager: true, import: 'default' })).map(([path, values]): [string, Values] => [nameOf(path), values])])
const own = new Map<string, Values>()
const parts = new Set(Array.from((design + colors).matchAll(/^ *(?:--)?([\w-]+):/gm), found => found[1]))

// The theme that the user chose, and the values that the windows show.
let chosen = FIRST
let shown: Values = {}

/** Show the theme `name`. */
function show(name = chosen) {
  const values = own.get(name) ?? builtin.get(name) ?? {}
  if (JSON.stringify(values) === JSON.stringify(shown)) return
  const { style } = document.documentElement
  const property = (part: string) => (part === 'color-scheme' ? part : `--${part}`)
  // The browser works out the styles of the whole web client once, after the last value. Reading a style in between would make it
  // do so for each value.
  for (const part of Object.keys(shown)) style.removeProperty(property(part))
  for (const [part, value] of Object.entries(values)) {
    if (parts.has(part)) style.setProperty(property(part), value)
    else tell(`themes/${name}.json has an unknown name '${part}'`, true)
  }
  shown = { ...values }
  changed()
}

/** Follow the theme that the workspace holds, and the files of the project. */
export function followTheme(rt: Runtime) {
  rt.subscribe(THEME, async () => {
    const text = await rt.read(THEME).then(whole, () => undefined)
    const name = typeof text === 'string' ? JSON.parse(text) : undefined
    chosen = typeof name === 'string' ? name : FIRST
    show()
  })
  followFiles(rt, 'file/themes/', own)

  // While the user goes through the list, the windows show each theme.
  commands.set('theme.choose', {
    title: 'Choose theme',
    run: () => {
      const names = [FIRST, ...[...new Set([...builtin.keys(), ...own.keys()])].filter(name => name !== FIRST).sort()]
      const choose = (name: string) => {
        // The windows keep the theme before the workspace has answered.
        chosen = name
        show()
        rt.write(THEME, name)
      }
      pick('Theme', names.map(name => ({ label: name, hint: name === chosen ? 'current' : undefined, value: name })), choose, show, [chosen])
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
