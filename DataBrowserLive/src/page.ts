// The display `page`: the HTML page that Julia shows for a value.

import { display } from './data'

display('page', {
  fits: probe => probe.kind === 'structure' && !!probe.representations?.includes('text/html'),
  draw: (body, { read }) => async () => {
    const reply = await read({ mime: 'text/html' })
    if (reply.kind !== 'representation') return
    // The page runs no script and reaches nothing of the client.
    const frame = document.createElement('iframe')
    frame.sandbox.add('allow-same-origin')
    frame.srcdoc = new TextDecoder().decode(reply.bytes)
    body.replaceChildren(frame)
  },
})
