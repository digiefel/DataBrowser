// The button "Pair device" and its panel. A click starts the pairing, and the panel shows the address of the workspace as a
// QR code, which the camera of the phone reads. If something is missing first, such as Tailscale, the panel says what to do,
// and the pairing starts once it is there. The host does each step (`src/Pairing.jl`); this panel follows the address
// `pairing`, whose value is JSON text:
//
//     {"step": "paired", "address": "https://desk.tail1234.ts.net:4300/…", "user": "ada@example.com", "devices": 1}
//
// An agent or a script starts and stops the same pairing in Julia, and the button then shows it too.

import { renderSVG } from 'uqr'
import { commands } from './commands'
import type { Runtime } from './runtime'
import { whole } from './runtime'

type Pairing = {
  step: 'checking' | 'install' | 'start' | 'https' | 'ready' | 'paired'
  link?: string
  user?: string
  address?: string
  devices?: number
}

// The host looks at Tailscale again this often, in milliseconds, while the panel is open.
const CHECK_EVERY = 2000

const element = (tag: string, className: string, ...children: (string | Node)[]) => {
  const made = document.createElement(tag)
  if (className) made.className = className
  made.append(...children)
  return made
}

/** Add the command of the button "Pair device", and show on the button whether the workspace is paired. */
export function followPairing(rt: Runtime) {
  let pairing: Pairing = { step: 'checking' }
  let panel: HTMLElement | undefined
  let checking = 0
  let failure = ''
  // Whether the panel still has to start the pairing. Once it did, a stop by an agent or a script closes the panel.
  let starting = false
  // Whether the host still does what the panel asked last.
  let busy = false
  let before: HTMLElement | null = null

  const close = () => {
    clearInterval(checking)
    panel?.remove()
    panel = undefined
    before?.focus()
  }
  const ask = async (name: string) => {
    busy = true
    await rt.request('pairing', name).catch(error => (failure = error.message))
    busy = false
    draw()
  }
  const button = (text: string, run: () => void, className = '') => {
    const made = element('button', className, text) as HTMLButtonElement
    made.onclick = run
    return made
  }
  const paragraph = (...children: (string | Node)[]) => element('p', '', ...children)
  const strong = (text = '') => element('b', '', text)
  const wait = (text: string): [Node[], Node[]] => [[paragraph(text)], []]

  // What each step shows, and its buttons.
  const steps: Record<Pairing['step'], () => [Node[], Node[]]> = {
    checking: () => wait('Looking for Tailscale …'),
    install: () => [
      [paragraph('The phone reaches this computer through Tailscale, a private network between your own devices. Install it on both, and sign in to the same account.')],
      [button('Get Tailscale', () => ask('pairing.open'), 'main')],
    ],
    start: () => wait('Open Tailscale on this computer and sign in.'),
    https: () => [
      [
        paragraph('The phone needs HTTPS. Turn on ', strong('HTTPS Certificates'), ' in the settings of Tailscale.'),
        paragraph('The name of this computer then goes into a public list of certificates.'),
      ],
      [button('Open settings', () => ask('pairing.open'), 'main')],
    ],
    ready: () => wait(failure ? '' : 'Starting …'),
    paired: () => {
      const code = element('div', 'code')
      // The color of the code stays black on white in a dark window too, since some cameras read no other.
      code.innerHTML = renderSVG(pairing.address!, { border: 2 })
      const devices = pairing.devices ?? 0
      return [
        [
          paragraph('Scan this code with your phone. Tailscale has to be on there, signed in as ', strong(pairing.user), '.'),
          code,
          element('p', 'state', devices ? `✓ ${devices} ${devices === 1 ? 'device' : 'devices'} connected` : 'Waiting for the phone …'),
          element('p', 'note', 'A paired device can run code on this computer. It works while this computer is awake.'),
        ],
        [button('Unpair', () => ask('pairing.stop')), button('Done', close, 'main')],
      ]
    },
  }

  const draw = () => {
    const paired = pairing.step === 'paired'
    for (const button of document.querySelectorAll('[data-command="device.pair"]')) button.classList.toggle('on', paired)
    if (!panel) return
    if (paired) starting = false
    else if (pairing.step === 'ready' && !starting) return close()
    const [text, buttons] = steps[pairing.step]()
    panel.firstElementChild!.replaceChildren(
      element('header', '', 'Pair device'),
      element('div', 'text', ...text, ...(failure ? [element('p', 'failed', failure)] : [])),
      ...(buttons.length ? [element('footer', '', ...buttons)] : []),
    )
  }
  const open = () => {
    if (panel) return
    before = document.activeElement as HTMLElement | null
    failure = ''
    starting = true
    // The picker takes the keyboard while it is on screen, so this panel is one too.
    panel = element('db-picker', '', element('div', 'pair'))
    const box = panel.firstElementChild as HTMLElement
    box.tabIndex = -1
    box.onkeydown = event => event.key === 'Escape' && close()
    panel.onclick = event => event.target === panel && close()
    document.body.append(panel)
    box.focus()
    draw()
    ask('pairing.start')
    // A failure stays on screen, and the user opens the panel again to try once more.
    checking = window.setInterval(() => failure || busy || ask(starting ? 'pairing.start' : 'pairing.check'), CHECK_EVERY)
  }

  commands.set('device.pair', { title: 'Pair device', run: open })
  rt.subscribe('pairing', async () => {
    pairing = JSON.parse(whole(await rt.read('pairing')))
    draw()
  })
  return draw
}
