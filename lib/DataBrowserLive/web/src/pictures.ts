// Pictures of the views, for an agent that wants to see what it made. The host asks every client that is connected, and
// each one answers, with the errors of the renderer (`errors.ts`) beside the picture:
//
//     agent ─ GET view/wave ─▶ host ─ pictures ─▶ page ─ window.picture ─▶ desktop app
//     agent ◀─ file, errors ── host ◀─ picture.give ─ page ◀───── PNG ──── desktop app
//
// The system takes the picture of the part of the window that shows the view, so it is what the user sees. A page in a
// browser of its own can take none, and gives the errors alone.

import { errorsFor } from './errors'
import type { Runtime } from './runtime'

declare global {
  interface Window {
    /** What the desktop app gives its page: `window` is the number of the window. */
    nativeWebViews?: { window: number }
  }
}

/** The element in which this page draws a view, and a promise that resolves once the view has nothing left to read. */
export type Shown = { body: HTMLElement; settled: () => Promise<void> }

// Whether something lies over `body`, such as a menu or the command palette: at one of 25 points spread over `body`, the
// page shows an element from elsewhere. The borders that the mouse grabs between the windows are not visible.
function covered(body: HTMLElement): boolean {
  const { x, y, width, height } = body.getBoundingClientRect()
  const at = [0.02, 0.25, 0.5, 0.75, 0.98]
  return at.some(across => at.some(down => {
    const top = document.elementFromPoint(x + across * width, y + down * height)
    return !!top && !body.contains(top) && !top.closest('.border')
  }))
}

/** Answer each picture that the host asks for. `find` gives where the page shows the view with an id, if it does. */
export function givePictures(rt: Runtime, find: (view: string) => Shown | undefined) {
  const answered = new Set<number>()
  const give = async (number: number, view: string) => {
    // A view that was added a moment ago has no window yet, or one without a size.
    const visible = () => !!find(view)?.body.clientWidth
    for (let tries = 0; tries < 40 && !visible(); tries++) await new Promise(resolve => setTimeout(resolve, 50))
    const shown = find(view)
    if (!shown) return rt.request('pictures', 'picture.give', { number, shown: false })
    await shown.settled()
    const { x, y, width, height } = shown.body.getBoundingClientRect()
    let bytes: Uint8Array | undefined
    let problem = ''
    if (!window.nativeWebViews) problem = 'the view is in a browser, and only the window of the desktop app gives pictures'
    else if (!width || !height) problem = 'the view is hidden in the window'
    else if (covered(shown.body)) problem = 'something lies over the view, such as an open menu or the command palette, so try again once the user closed it'
    else
      try {
        bytes = await rt.request('window/', 'window.picture', { window: window.nativeWebViews.window, x, y, width, height })
      } catch (error) {
        problem = (error as Error).message
      }
    await rt.request('pictures', 'picture.give', { number, shown: true, bytes, problem, errors: errorsFor(view) })
  }
  rt.subscribe('pictures', async () => {
    const reply = await rt.read('pictures')
    if (reply.kind !== 'table') return
    for (const { number, view } of reply.table.toArray()) {
      if (answered.has(Number(number))) continue
      answered.add(Number(number))
      give(Number(number), String(view)).catch(error => console.error(error))
    }
  })
}
