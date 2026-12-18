// The declaration is in Julia: kind :smart, input items, output selection, and the state views and
// expanded. SmartView shows each value with the display that fits it (see data.ts), or with the one
// that a person picked for the values of its type. The state `views` keeps these choices, the kind
// of the display by the name of the type.

import { dataView, displays, element, fitting } from './data'
import { pick } from './picker'
import { renderer } from './renderer'
import { whole, type Reply } from './runtime'

export default renderer('smart', (el, rt, view) => {
  let views: Record<string, string> = {}
  const choose = (probe: Reply) => {
    const picked = views[probe.type ?? '']
    return displays.has(picked) ? picked : fitting(probe)
  }
  // The choices come first, so that no value shows in another way before them.
  const readViews = async () => (views = (whole(await rt.read(view.state.views)) as Record<string, string> | null) ?? {})
  readViews().then(() => {
    // Each title has a button with the name of the display, which picks another one.
    const redraw = dataView(el, rt, view, choose, (title, probe) => {
      const button = title.querySelector<HTMLElement>('.value-pick') ?? element('button', 'value-pick')
      title.append(button)
      button.hidden = !probe?.type || probe.working || probe.kind === 'failure'
      if (!probe || button.hidden) return
      const type = probe.type!
      button.textContent = `${choose(probe)} ▾`
      button.onclick = () =>
        pick('Show as', [...displays.keys()].map(kind => ({ label: kind, hint: kind === choose(probe) ? '✓' : '', value: kind })), kind => {
          const { [type]: _, ...others } = views
          // The display that fits the value needs no entry.
          rt.write(view.state.views, (views = kind === fitting(probe) ? others : { ...others, [type]: kind }))
          redraw()
        })
    })
    // The state can also change in the host or in another window.
    rt.subscribe(view.state.views, () => readViews().then(redraw))
  })
})
