// The display `text`: a text, read in pieces as it scrolls; bytes as hexadecimal numbers; a single
// value; or the text that the REPL prints for any other value.

import { display, element } from './data'
import { cell } from './table'

const TEXT = 1 << 16 // the number of bytes of a text read at once
const BYTES = 1 << 12 // the number of bytes shown

display('text', {
  // A structure without fields, such as a function, has nothing else to show.
  fits: probe => probe.kind === 'text' || probe.kind === 'bytes' || probe.kind === 'scalar' || (probe.kind === 'structure' && probe.total === 0),
  draw(body, { probe, read }) {
    if (probe.kind === 'text') {
      // The text is read in pieces: the next piece follows when the end of the last one scrolls into sight.
      const text = element('pre', 'value-text')
      body.replaceChildren(text)
      let end = 0
      let reading = false
      const more = async () => {
        if (reading || end >= probe.total || body.scrollTop + 2 * body.clientHeight < body.scrollHeight) return
        reading = true
        const reply = await read({ range: [end, end + TEXT] })
        if (reply.kind === 'text') {
          text.append(reply.text)
          end = reply.range[1] > end ? reply.range[1] : probe.total
        }
        reading = false
        more()
      }
      body.onscroll = more
      return more
    }
    if (probe.kind === 'bytes')
      // TODO: the bytes after the first BYTES.
      return async () => {
        const reply = await read({ range: [0, BYTES] })
        if (reply.kind !== 'bytes') return
        const lines = []
        for (let at = 0; at < reply.bytes.length; at += 16)
          lines.push(at.toString(16).padStart(8, '0') + '  ' + [...reply.bytes.subarray(at, at + 16)].map(byte => byte.toString(16).padStart(2, '0')).join(' '))
        body.replaceChildren(element('pre', 'value-text', lines.join('\n')), element('div', 'value-note', `${reply.total} bytes`))
      }
    if (probe.kind === 'scalar') {
      const shown = cell(probe.value)
      shown.classList.add('value-scalar')
      body.replaceChildren(shown)
      return async () => {}
    }
    return async () => {
      const reply = await read({ mime: 'text/plain' })
      if (reply.kind === 'representation') body.replaceChildren(element('pre', 'value-text', new TextDecoder().decode(reply.bytes)))
    }
  },
})
