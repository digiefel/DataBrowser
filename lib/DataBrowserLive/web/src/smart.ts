// The declaration is in Julia: kind :smart, input items, output selection, and the states views,
// expanded and range. The SmartView shows the data of each item through a data view (see data.ts).
// Each title has a button with the name of the data view, which picks another one among those that
// can show the value; the state `views` keeps the choice for the type of the value, and "Automatic"
// takes it back. A new choice gives the entries of the items of that type new revisions, and their
// sections draw again.

import { dataView, element, shortName } from './data'
import { pick } from './picker'
import { renderer } from './renderer'
import { at, whole } from './runtime'

export default renderer('smart', (el, rt, view) => {
  dataView(el, rt, view, (title, shown) => {
    const button = title.querySelector<HTMLElement>('.value-pick') ?? element('button', 'value-pick')
    title.append(button)
    button.hidden = !shown
    if (!shown) return
    button.textContent = `${shortName(shown.view)} ▾`
    button.onclick = async () => {
      const names = ((whole(await rt.read(at(shown.address, 'views'))) as unknown[] | null) ?? []).map(String)
      const choices = [{ label: 'Automatic', hint: '', value: '' }, ...names.map(name => ({ label: shortName(name), hint: name === shown.view ? '✓' : '', value: name }))]
      pick('Show as', choices, name => rt.write(at(view.state.views, shown.type), name ? { type: name } : null))
    }
  })
})
