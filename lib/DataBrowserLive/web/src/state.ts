// The states of a view as its renderer uses them. Several windows can show one view, also on several
// devices, and scripts can change it too. This file keeps `view.state` in step with all of them, so
// a renderer only says how to show a value:
//
//     the user sorts here ──▶ view.write({ sort }) ──┬──▶ view.state.sort ──▶ the function given to view.follow
//                                                    └──▶ the workspace
//     another window sorts ──▶ the workspace ──▶ view.state.sort ──▶ the function given to view.follow
//
// The workspace also sends back what this window wrote. When the user drags the border of a column,
// the window can be ahead of the workspace by several widths. An answer that left the workspace before
// it had the last one would move the column back, so this file ignores that answer:
//
//     this window      width 80 ──▶ width 90 ───────────────────────▶ 90
//     the workspace         └─────▶ 80 ──▶ "80" arrives after 90: ignored

import type { DeclaredView, View } from './renderer'
import { whole, type Runtime } from './runtime'

const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b)

/** The view `declared` with `state`, `write` and `follow`, for one window that reaches the workspace through `rt`. */
export function withState(rt: Runtime, declared: DeclaredView): View {
  const addresses: Record<string, string> = { ...declared.addresses, ...declared.outputs }
  const state: Record<string, any> = {}
  const followers: { names: string[]; f: () => unknown }[] = []
  // For each followed state: the number of writes of this window, how many of them the workspace has not
  // answered, and whether to read the state again after the last answer.
  const followed = new Map<string, { writes: number; unanswered: number; again: boolean }>()

  const at = (name: string) => {
    if (!(name in addresses)) throw new Error(`The view '${declared.id}' has no state '${name}'`)
    return addresses[name]
  }
  const entry = (name: string) => followed.get(name) ?? followed.set(name, { writes: 0, unanswered: 0, again: false }).get(name)!
  const changed = (names: string[]) => {
    for (const follower of followers) {
      if (follower.names.some(name => names.includes(name)) && follower.names.every(name => name in state)) follower.f()
    }
  }

  const read = async (name: string): Promise<unknown> => {
    const own = entry(name)
    const before = own.writes
    const value = whole(await rt.read(at(name)))
    if (own.unanswered) return (own.again = true)
    if (own.writes !== before) return read(name)
    if (name in state && same(state[name], value)) return
    state[name] = value
    changed([name])
  }

  return {
    ...declared,
    state,
    write(values) {
      const names = Object.keys(values)
      for (const name of names) {
        const own = entry(name)
        const address = at(name)
        state[name] = values[name]
        own.writes++
        own.unanswered++
        rt.write(address, values[name]).then(refused => {
          // The workspace keeps its value when it refuses a write, so the state returns to it.
          own.again ||= refused !== undefined
          if (--own.unanswered || !own.again) return
          own.again = false
          read(name).catch(console.error)
        })
      }
      changed(names)
    },
    follow(names, f) {
      const known = new Set(followers.flatMap(follower => follower.names))
      followers.push({ names, f })
      for (const name of names) if (!known.has(name)) rt.subscribe(at(name), () => read(name))
      if (names.every(name => name in state)) f()
    },
  }
}
