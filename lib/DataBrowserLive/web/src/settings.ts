// The settings screen: the settings of the project, its modules, and the keys of this client. It opens above the
// status bar, at the right, and the windows stay usable, so the user sees at once what a change does.
//
// The host lists the settings and the modules at the addresses `config` and `modules`, each with its value and its
// docstring. The screen draws one line for each, so a new setting or module needs no code here:
//
//     config    name, value, given, about  ──▶  a switch, or a field for a number or a text
//     modules   name, on, about            ──▶  a switch

import { run } from './commands'
import { phone } from './phone'
import type { Workspace } from './runtime'

/** One line of the screen. `given` is the value that "Reset" brings back, and `about` the text in Markdown. */
type Setting = { name: string; title: string; value: unknown; given: unknown; about: string }

const html = (text: string) => text.replace(/[&<>"]/g, c => `&#${c.charCodeAt(0)};`)
// The parts of Markdown that docstrings use inside a sentence: links to other docstrings, code and italics.
const inline = (text: string) =>
  html(text).replace(/\[([^\]]*)\]\([^)]*\)/g, '$1').replace(/`([^`]*)`/g, '<code>$1</code>').replace(/\*([^*]+)\*/g, '$1')

// The title of a setting: `cache_memory_limit` is "Cache memory limit". A name that ends in `_s` holds seconds, so its title ends in "(s)".
const titled = (name: string) => (name[0].toUpperCase() + name.slice(1)).replace(/_s$/, ' (s)').replaceAll('_', ' ')

// The line of a setting. `write` gives the reason when the workspace refuses a value. The function that is returned
// shows the setting again after a change, and leaves a field that the user edits as it is.
function line(first: Setting, write: (value: unknown) => Promise<string | undefined>): [HTMLElement, (setting: Setting) => void] {
  let setting = first
  const el = document.createElement('div')
  el.className = 'setting'
  el.innerHTML = `<label></label><button class="reset">Reset</button><input spellcheck="false"><p></p>`
  const [label, reset, input, about] = [...el.children] as [HTMLLabelElement, HTMLButtonElement, HTMLInputElement, HTMLElement]
  label.htmlFor = input.id = `setting-${setting.name}`
  label.textContent = setting.title
  const toggle = typeof setting.value === 'boolean'
  input.type = toggle ? 'checkbox' : 'text'

  // The first sentence, and the others after a click. A period inside code, as in `0.5 .. 3`, ends no sentence.
  const [sentence] = setting.about.match(/^(?:`[^`]*`|[^`])*?\.(?=\s|$)/) ?? [setting.about]
  let whole = false
  const explain = () => {
    about.className = sentence === setting.about ? '' : 'more'
    about.title = about.className && !whole ? 'Show more' : ''
    about.innerHTML = inline(whole ? setting.about : sentence)
  }
  about.onclick = () => {
    if (input.classList.contains('invalid') || !about.className || String(getSelection())) return
    whole = !whole
    explain()
  }

  const draw = () => {
    if (toggle) input.checked = setting.value as boolean
    else input.value = String(setting.value)
    input.classList.remove('invalid')
    reset.hidden = setting.value === setting.given
    explain()
  }
  const change = async (value: unknown) => {
    const refused = await write(value)
    if (toggle && refused !== undefined) draw()
    input.classList.toggle('invalid', refused !== undefined)
    if (refused === undefined) return explain()
    about.className = 'failed'
    about.textContent = refused!.replace(/^ArgumentError: /, '')
  }
  // The host checks the value, so a text that is no number goes to it as it is.
  input.onchange = () => {
    const text = input.value.trim()
    change(toggle ? input.checked : typeof setting.value === 'number' && text && !Number.isNaN(Number(text)) ? Number(text) : text)
  }
  // Enter saves the field, as leaving it does. Escape gives back the value of the workspace.
  input.onkeydown = event => {
    if (toggle || (event.key !== 'Enter' && event.key !== 'Escape')) return
    event.stopPropagation()
    if (event.key === 'Escape') draw()
    el.closest<HTMLElement>('db-settings')!.focus()
  }
  reset.onclick = () => change(setting.given)
  draw()
  return [el, now => {
    const changed = now.value !== setting.value
    setting = now
    if (changed || document.activeElement !== input) draw()
  }]
}

/** Show the settings screen, or close it when it is open. */
export function toggleSettings(ws: Workspace) {
  const open = document.querySelector<HTMLElement>('db-settings')
  if (open) return open.dispatchEvent(new Event('close'))

  const before = document.activeElement as HTMLElement | null
  const panel = document.createElement('db-settings')
  panel.tabIndex = -1
  panel.innerHTML = `
    <header>Settings<button class="close" title="Close · Escape">×</button></header>
    <div class="settings-body">
      <h3>Project</h3>
      <p class="unsaved" hidden>“Save” is off, so changes last only until the workspace closes.</p>
      <section class="config"></section>
      <h3>Modules</h3>
      <section class="modules"></section>
      <h3>DataBrowserLive</h3>
      <div class="setting"><label>Keys</label><button class="change-keys">Change…</button><p>The keys that run each command.</p></div>
    </div>`
  const $ = <T extends HTMLElement>(selector: string) => panel.querySelector<T>(selector)!

  // Follow the table at `address`, with a line for each of its rows in the section of the same name.
  const follow = (address: string, setting: (row: any) => Setting, changed = (_: Setting[]) => {}) => {
    const lines = new Map<string, ReturnType<typeof line>>()
    return ws.subscribe(address, async () => {
      const reply = await ws.read(address).catch(() => null)
      if (reply?.kind !== 'table') return
      const settings = reply.table.toArray().map(setting)
      for (const one of settings) {
        const found = lines.get(one.name)
        if (found) found[1](one)
        else lines.set(one.name, line(one, value => ws.write(`${address}/${one.name}`, value)))
      }
      // The place of a line changes only when a line comes or goes, since moving an element takes the keyboard from it.
      const all = settings.map(({ name }) => lines.get(name)![0])
      const section = $(`.${address}`)
      if (all.length !== section.children.length || all.some((el, index) => el !== section.children[index])) section.replaceChildren(...all)
      ;(section.previousElementSibling as HTMLElement).classList.toggle('empty', !all.length)
      changed(settings)
    })
  }
  const stops = [
    follow('config', ({ name, value, given, about }) =>
      ({ name, title: titled(name), value: JSON.parse(value), given: JSON.parse(given), about }),
      settings => ($('.unsaved').hidden = settings.find(({ name }) => name === 'save')?.value !== false)),
    follow('modules', ({ name, on, about }) => ({ name, title: name, value: on, given: true, about })),
  ]
  const close = () => {
    stops.forEach(stop => stop())
    panel.remove()
    before?.focus()
  }
  panel.addEventListener('close', close)
  panel.onkeydown = event => {
    if (event.key !== 'Escape') return
    event.stopPropagation()
    close()
  }
  $('.close').onclick = close
  $('.change-keys').onclick = () => run('keys.change')
  // A phone has no keys.
  if (phone) $('.change-keys').parentElement!.previousElementSibling!.remove(), $('.change-keys').parentElement!.remove()
  document.body.append(panel)
  panel.focus()
}
