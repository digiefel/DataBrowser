// The panel that connects a phone: it shows the present step of the setup, asks the user for permission, and
// then shows the address as a QR code, which the camera of the phone reads. The host looks at Tailscale and
// does each step (`src/Phone.jl`); this panel follows the address `phone`, whose value is JSON text:
//
//     {"step": "permission", "computer": "desk.tail1234.ts.net", "user": "ada@example.com", "asked": false}
//
// The panel also opens by itself when an agent asks to connect a phone. Then `asked` is true, and the agent waits for
// the user to click Allow or Don't allow.

import { renderSVG } from 'uqr'
import { commands } from './commands'
import type { Runtime } from './runtime'
import { whole } from './runtime'

type Setup = {
  step: 'checking' | 'install' | 'start' | 'https' | 'permission' | 'connected'
  link?: string
  computer?: string
  user?: string
  address?: string
  phones?: number
  asked?: boolean
}

// The host looks at Tailscale again this often, in milliseconds, while the panel is open.
const CHECK_EVERY = 2000

const element = (tag: string, className: string, ...children: (string | Node)[]) => {
  const made = document.createElement(tag)
  if (className) made.className = className
  made.append(...children)
  return made
}

/** Add the command that connects a phone, and show its panel when an agent asks for it. */
export function followPhones(rt: Runtime) {
  let setup: Setup = { step: 'checking' }
  let panel: HTMLElement | undefined
  let checking = 0
  let failure = ''
  // Whether the host does what the user clicked, such as Allow.
  let busy = false
  let before: HTMLElement | null = null

  const close = () => {
    clearInterval(checking)
    panel?.remove()
    panel = undefined
    before?.focus()
  }
  const ask = async (name: string) => {
    if (busy) return
    failure = ''
    busy = name !== 'phone.open'
    draw()
    await rt.request('phone', name).catch(error => (failure = error.message))
    busy = false
    draw()
  }
  // Closing the panel is no permission, so an agent that waits gets a no.
  const leave = () => {
    if (setup.asked && setup.step !== 'connected') rt.request('phone', 'phone.refuse').catch(() => {})
    close()
  }

  const button = (text: string, run: () => void, className = '') => {
    const made = element('button', className, text) as HTMLButtonElement
    made.disabled = busy
    made.onclick = run
    return made
  }
  const paragraph = (...children: (string | Node)[]) => element('p', '', ...children)
  const strong = (text = '') => element('b', '', text)

  // What each step shows, and its buttons.
  const steps: Record<Setup['step'], () => [Node[], Node[]]> = {
    checking: () => [[paragraph('Looking for Tailscale …')], []],
    install: () => [
      [paragraph('The phone reaches this computer through Tailscale, a private network between your own devices. Install it on this computer and on the phone, and sign in to the same account on both.')],
      [button('Get Tailscale', () => ask('phone.open'), 'main')],
    ],
    start: () => [[paragraph('Open Tailscale on this computer and sign in. This panel goes on by itself.')], []],
    https: () => [
      [paragraph('Your Tailscale network has HTTPS turned off, and the phone needs it. Turn on ', strong('HTTPS Certificates'), ' in the settings of Tailscale. This panel goes on by itself.')],
      [button('Open the settings', () => ask('phone.open'), 'main')],
    ],
    permission: () => [
      [
        ...(setup.asked ? [paragraph(strong('An agent asks you to connect a phone.'))] : []),
        paragraph('Every device signed in to Tailscale as ', strong(setup.user), ' can then open this workspace, and run any code on this computer.'),
        paragraph('It ends when you disconnect, or when Julia ends. The name of this computer, ', strong(setup.computer), ', goes into a public list of certificates.'),
      ],
      [button(setup.asked ? "Don't allow" : 'Cancel', leave), button(busy ? 'Connecting …' : 'Allow', () => ask('phone.connect'), 'main')],
    ],
    connected: () => {
      const code = element('div', 'code')
      // The color of the code stays black on white in a dark window too, since some cameras read no other.
      code.innerHTML = renderSVG(setup.address!, { border: 2 })
      return [
        [
          paragraph('Scan this code with the camera of the phone. Tailscale has to run there, signed in as ', strong(setup.user), '.'),
          code,
          element('p', 'state', setup.phones ? '✓ The phone is connected' : 'Waiting for the phone …'),
          paragraph('In Safari, Share and then Add to Home Screen keeps it as an app. This computer has to stay awake.'),
        ],
        [button('Disconnect', () => ask('phone.disconnect')), button('Done', close, 'main')],
      ]
    },
  }

  const draw = () => {
    if (!panel) return
    const [text, buttons] = steps[setup.step]()
    const box = panel.firstElementChild!
    box.replaceChildren(
      element('header', '', 'Connect a phone'),
      element('div', 'text', ...text, ...(failure ? [element('p', 'failed', failure)] : [])),
      ...(buttons.length ? [element('footer', '', ...buttons)] : []),
    )
  }
  const open = () => {
    if (panel) return
    before = document.activeElement as HTMLElement | null
    failure = ''
    // The picker takes the keyboard while it is on screen, so this panel is one too.
    panel = element('db-picker', '', element('div', 'connect'))
    const box = panel.firstElementChild as HTMLElement
    box.tabIndex = -1
    // No key allows the connection: the user may be typing when the panel opens.
    box.onkeydown = event => event.key === 'Escape' && leave()
    panel.onclick = event => event.target === panel && leave()
    document.body.append(panel)
    box.focus()
    draw()
    const check = () => busy || rt.request('phone', 'phone.check').catch(() => {})
    check()
    checking = window.setInterval(check, CHECK_EVERY)
  }

  commands.set('phone.connect', { title: 'Connect a phone', run: open })
  rt.subscribe('phone', async () => {
    const before = JSON.stringify(setup)
    setup = JSON.parse(whole(await rt.read('phone')))
    if (setup.asked && setup.step === 'permission') open()
    if (JSON.stringify(setup) !== before) draw()
  })
}
