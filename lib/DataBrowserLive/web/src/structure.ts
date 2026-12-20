// The display of a StructureView: the fields of a structure, one line for each. A field that holds
// more than a short value opens to that value, under its line, through the data view that the host
// chose for it: the field is an entry of its own, at the address of the output followed by the name
// of the field. The state `expanded` of the data view of the item keeps which fields are open.
// TODO: the fields after the first FIELDS.

import { display, element } from './data'
import { at } from './runtime'

const FIELDS = 200 // the number of fields shown

display('StructureView', {
  draw(body, { address, key: parent, read, view }) {
    const list = element('div', 'value-fields')
    body.replaceChildren(list)
    const open = new Map<string, () => Promise<unknown>>()
    return async () => {
      const reply = await read({ fields: [0, FIELDS] })
      if (reply.kind !== 'structure') return
      const names = reply.fields.map(field => field.name).join('\n')
      if (list.dataset.names === names) return Promise.all([...open.values()].map(redraw => redraw()))
      list.dataset.names = names
      open.clear()
      list.replaceChildren(
        ...reply.fields.map(field => {
          const line = element('div', 'value-field')
          const inside = element('div', 'value-inside')
          const key = [...parent, field.name].join('/')
          const short = field.value != null || field.kind === 'scalar'
          const twisty = element('button', 'value-twisty', short ? '' : '▸')
          const toggle = async (show: boolean) => {
            twisty.textContent = show ? '▾' : '▸'
            inside.hidden = !show
            open.delete(key)
            if (!show) return inside.replaceChildren()
            const below = element('div', 'value-body')
            inside.replaceChildren(below)
            const redraw = () => view.inside(below, at(address, field.name), [...parent, field.name])
            open.set(key, redraw)
            await redraw()
          }
          inside.hidden = true
          line.append(twisty, element('span', 'value-name', field.name), element('span', short ? 'value-short' : 'value-summary', short ? String(field.value ?? '') : field.summary))
          if (!short) {
            line.onclick = () => {
              const before = view.expanded(parent[0])
              view.setExpanded(parent[0], before.includes(key) ? before.filter(other => other !== key) : [...before, key])
              toggle(!before.includes(key))
            }
            if (view.expanded(parent[0]).includes(key)) toggle(true)
          }
          const entry = element('div', 'value-entry')
          entry.append(line, inside)
          return entry
        }),
      )
    }
  },
})
