// The display of a PageView: the HTML page that Julia shows for a value, which is the output of the
// data view, as text.

import { display } from './data'

display('PageView', {
  draw: (body, { read }) => async () => {
    const reply = await read({})
    if (reply.kind !== 'text') return
    // The page runs no script and reaches nothing of the client.
    const frame = document.createElement('iframe')
    frame.sandbox.add('allow-same-origin')
    frame.srcdoc = reply.text
    body.replaceChildren(frame)
  },
})
