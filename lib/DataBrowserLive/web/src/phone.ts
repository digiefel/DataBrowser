// What the web client does differently on a phone. The windows, their commands and their views are those of the
// desktop. The layout of a phone has its own address in the workspace, and it is drawn as screens:
//
//     layout                              desktop                 phone
//     ──────                              ───────                 ─────
//     right ┬ tree                        ┌──────┬──────┐         ┌──────┐  ┌──────┐
//           └ down ┬ plot                 │ tree │ plot │         │ tree │  │ plot │
//                  └ metadata             │      ├──────┤         │      │  ├──────┤
//                                         │      │ meta │         │      │  │ meta │
//                                         └──────┴──────┘         └──────┘  └──────┘
//                                         the whole layout        one screen, and the next after a swipe
//
// A native app that shows the web client in a web view gets the same.

import './phone.css'

/** Whether the screen is that of a phone: small, and used with a finger. */
export const phone = ['width', 'height'].some(side => matchMedia(`(pointer: coarse) and (max-${side}: 600px)`).matches)
document.documentElement.classList.toggle('phone', phone)

/** The height of a line in a list, and of a row in a table, in pixels. A finger needs more than a mouse. The styles read them as `--line-height` and `--row-height`. */
export const LINE_HEIGHT = phone ? 40 : 22
export const ROW_HEIGHT = phone ? 40 : 24
document.documentElement.style.setProperty('--line-height', `${LINE_HEIGHT}px`)
document.documentElement.style.setProperty('--row-height', `${ROW_HEIGHT}px`)

/**
 * The commands in the menu of a window, by group, with their titles there. A desktop has keys, title-bar buttons and
 * drags for them.
 */
export const MENU: Record<string, Record<string, string>> = {
  View: {
    'window.rename': 'Rename',
    'window.open-view': 'Show another view here',
    'window.close': 'Remove',
  },
  Arrange: {
    'window.swap-left': 'Move left',
    'window.swap-right': 'Move right',
    'screen.join': 'Put on the screen beside it',
    'screen.leave': 'Give a screen of its own',
    'window.split-down': 'Copy below',
    'window.split-right': 'Copy to a new screen',
    'window.undo': 'Undo',
  },
  Workspace: {
    'status.open': 'Status',
    'settings.open': 'Settings',
    'palette.open': 'All commands',
  },
}
