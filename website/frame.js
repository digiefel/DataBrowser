// A view that is an HTML page runs in a frame, on this page as in DataBrowserLive. The page reaches the workspace through the object
// `databrowser`, whose functions here answer from `values`:
//
//     read('item/…/metadata') ──▶ values['item/…/metadata']
import { still } from './pieces.js'

// The script that runs first in the frame. It gets the values, and new ones each time that this page sends a message.
const bridge = (values, look) => `<script>{
  let values = ${JSON.stringify(values)}
  const followers = new Set(), root = document.documentElement
  root.style.colorScheme = '${look}'
  self.databrowser = {
    view: { id: 'view', state: {} },
    read: async address => values[address] ?? { fields: [] },
    subscribe(address, f) { followers.add(f); queueMicrotask(f); return () => followers.delete(f) },
    write() {}, request: async () => {}
  }
  addEventListener('message', e => {
    if (e.data.look) root.style.colorScheme = e.data.look
    if (e.data.values) { values = e.data.values; for (const f of [...followers]) f() }
  })
}<\/script>`
const look = () => document.documentElement.dataset.look

/** Return the frame `view` that shows the page `source`, and a function `send` that gives it other values. */
export function frame(source, title, values) {
  const view = document.createElement('iframe'),
    post = message => view.contentWindow?.postMessage(message, '*')
  view.sandbox.add('allow-scripts')
  view.title = title
  view.srcdoc = bridge(values, look()) + source
  addEventListener('themechange', () => post({ look: look() }))
  return { view, send: values => post({ values }) }
}
