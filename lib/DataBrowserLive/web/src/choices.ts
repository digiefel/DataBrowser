// The menu for the choices of a view. The code of a view can have several choices, such as a merge and a filter, or the plots that fit the items of a `MakieView` (see `views/<view id>/code`). A button
// shows the picked one, and a click on it lists them:
//
//     Table  Tree                      ← the title bar
//     strongest_first ∘ merged ▾       ← the button, there only when the view has code to choose
//
import { commands } from './commands'
import { pick, type Choice } from './picker'
import type { DeclaredView } from './renderer'
import type { Workspace } from './runtime'

/** `choice` is the value that picks the function when a client writes it to the state `choice`, as JSON text; null for a plot view without items, which has a pick for each type of item. */
export type CodeChoice = { label: string; picked: boolean; choice: string | null }

// Choose the code of the focused window, such as the plot of its items.
commands.set('view.choose', {
  title: 'Choose code or plot',
  run: () => document.querySelector<HTMLButtonElement>('db-window.focused .choose:not([hidden])')?.click(),
})

/** The kinds of view whose renderer puts the button in a row of its own. */
export const ownMenus = new Set<string>()

/** Call `f` with the choices for the code of `view`, now and after each change; the list is empty for a view without code of its own. The returned functions stop this. */
export function followChoices(ws: Workspace, view: DeclaredView, f: (choices: CodeChoice[]) => void): (() => void)[] {
  if (!view.addresses.choice) return []
  const address = `views/${view.id}/code`
  const read = async () => {
    // The view can be gone before its answer comes.
    const reply = await ws.read(address, { columns: ['label', 'picked', 'choice'] }).catch(() => undefined)
    f(reply?.kind === 'table' ? reply.table.toArray().filter(({ choice }) => choice !== null) : [])
  }
  return [ws.subscribe(address, read), ws.subscribe(view.addresses.choice, read)]
}

/** The choices of `choices` as the picker lists them; each writes its value to the state `choice` of `view`. */
export const listed = (choices: CodeChoice[], ws: Workspace, view: DeclaredView): Choice<() => unknown>[] =>
  choices.map(({ label, picked, choice }) => ({ label, hint: picked ? '✓' : '', value: () => ws.write(view.addresses.choice, JSON.parse(choice!)) }))

/** The button for the choices of `view`, and the functions that stop it. */
export function choiceButton(ws: Workspace, view: DeclaredView): { button: HTMLElement; stops: (() => void)[] } {
  const button = document.createElement('button')
  button.className = 'choose'
  button.title = 'Choose the code of the view'
  button.dataset.command = 'view.choose'
  button.hidden = true
  const stops = followChoices(ws, view, choices => {
    button.hidden = !choices.length
    button.textContent = choices.find(({ picked }) => picked)?.label ?? ''
    button.onclick = event => {
      event.stopPropagation()
      pick('Code', listed(choices, ws, view), run => run())
    }
  })
  return { button, stops }
}
