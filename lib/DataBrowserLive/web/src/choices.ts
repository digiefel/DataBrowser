// The menu for the choices of a view. A view can have several codes to choose from, such as a merge and a filter (see `views/<view id>/code`). A button below the title bar shows
// the picked one, and a click on it lists them:
//
//     Table  Tree                      ← the title bar
//     strongest_first ∘ merged ▾       ← the button, there only when the view has several choices
//
// A plot has one such button for all its choices: the plots of a `MakieView` and its code are in one list.

import { pick, type Choice } from './picker'
import type { DeclaredView } from './renderer'
import type { Workspace } from './runtime'

export type CodeChoice = { label: string; picked: boolean }

/** The kinds of view whose renderer draws the button itself. */
export const ownMenus = new Set<string>()

/** Call `f` with the choices for the code of `view`, now and after each change; the list is empty if there is nothing to choose. The returned functions stop this. */
export function followChoices(ws: Workspace, view: DeclaredView, f: (choices: CodeChoice[]) => void): (() => void)[] {
  if (!view.addresses.choice) return []
  const address = `views/${view.id}/code`
  const read = async () => {
    // The view can be gone before its answer comes.
    const reply = await ws.read(address, { columns: ['label', 'state', 'picked'] }).catch(() => undefined)
    const found: (CodeChoice & { state: string })[] = reply?.kind === 'table' ? reply.table.toArray() : []
    // The plots of a `MakieView` that has no code of its own are choices too, which its state `plot` picks.
    f(found.length > 1 && found[0].state === 'choice' ? found : [])
  }
  return [ws.subscribe(address, read), ws.subscribe(view.addresses.choice, read)]
}

/** The choices of `choices` as the picker lists them, under the heading `group`; each calls `chosen` with its label. */
export const listed = (choices: CodeChoice[], group: string, chosen: (label: string) => unknown): Choice<() => unknown>[] =>
  choices.map(({ label, picked }) => ({ label, group, hint: picked ? '✓' : '', value: () => chosen(label) }))

/** The button for the choices of `view`, and the functions that stop it. */
export function choiceButton(ws: Workspace, view: DeclaredView): { button: HTMLElement; stops: (() => void)[] } {
  const button = document.createElement('button')
  button.className = 'choose'
  button.title = 'Choose the code of the view'
  button.hidden = true
  const stops = followChoices(ws, view, choices => {
    button.hidden = !choices.length
    button.textContent = choices.find(({ picked }) => picked)?.label ?? ''
    button.onclick = () => pick('Code', listed(choices, 'Code', choice => ws.write(view.addresses.choice, choice)), run => run())
  })
  return { button, stops }
}
