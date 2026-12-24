// The errors of the renderers, so that an agent that writes a mod can read them (`pictures.ts`). Each error belongs to a
// view, to a mod, or to the page when nothing says which renderer it comes from:
//
//     render or a subscription of the view `wave` throws ──▶ view/wave
//     mods/wave.js does not load, or a click in it throws ──▶ mods/wave.js
//     any other uncaught error                            ──▶ page
//
// The errors of a view go when it draws again, and those of a mod when it loads again. The console shows them all too.

// For each view, mod or `page`, its last errors.
const kept = new Map<string, string[]>()
const KEPT = 20

// The address from which each JavaScript mod was imported, with the path of its file: an error names the address.
const sources = new Map<string, string>()

/** The JavaScript mod at `path`, such as `mods/wave.js`, was imported from the address `url`. */
export const importedFrom = (url: string, path: string) => void sources.set(url, path)

// The text of an error: its message and where it was thrown, with the paths of the mods.
function textOf(error: unknown): string {
  const { stack, message } = (error ?? {}) as { stack?: string; message?: string }
  // The stack of Chromium starts with the message, and the one of WebKit has the places only.
  let text = !stack ? String(message ?? error) : stack.includes(message ?? '') ? stack : `${error}\n${stack}`
  for (const [url, path] of sources) text = text.replaceAll(url, path)
  return text.trim()
}

/** Keep `error` under `place`: `view/<view id>`, the path of a mod, or `page`. */
export function keepError(place: string, error: unknown) {
  const errors = kept.get(place) ?? []
  const text = textOf(error)
  // A renderer that fails for each frame would push out the other errors.
  if (errors.at(-1) !== text) errors.push(text)
  kept.set(place, errors.slice(-KEPT))
}

/** Forget the errors of `place`. */
export const forgetErrors = (place: string) => void kept.delete(place)

/** The errors that concern a view: its own, and those of the mods and the page, each after the place where it belongs. */
export const errorsFor = (view: string): string[] =>
  [...kept].filter(([place]) => place === `view/${view}` || !place.startsWith('view/')).flatMap(([place, errors]) => errors.map(error => `${place}: ${error}`))

// An error that nothing caught, such as one in the handler of a click.
function uncaught(error: unknown, file = '') {
  const text = file + String((error as Error)?.stack ?? '')
  const found = [...sources].find(([url]) => text.includes(url))
  keepError(found ? found[1] : 'page', error)
}
window.addEventListener('error', event => uncaught(event.error ?? event.message, event.filename))
window.addEventListener('unhandledrejection', event => uncaught(event.reason))
