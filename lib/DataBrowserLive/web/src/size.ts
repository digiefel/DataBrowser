// The size of what several windows show at once: a terminal, or a view whose output has a size, such as the figure of a plot. The process in a terminal lays out
// its text for one size, and Makie lays out a figure for one size, while the same view can be open on a computer and on a phone. So the window that the user
// works in gives it its size, and the other windows show it at that size:
//
//     the user clicks in the window on the computer ──▶ size 900 × 600 ──▶ the window on the phone shows 900 × 600, scaled to fit
//     the user taps the window on the phone         ──▶ size 380 × 600 ──▶ the window on the computer shows 380 × 600, scaled to fit

import type { View } from './renderer'

const same = (a: number[], b: number[]) => a.length === b.length && a.every((length, i) => length === b[i])

/** Whether the user works in the window with `el`: it has the keyboard focus, and so has the client. */
const inUse = (el: Element) => document.hasFocus() && (el.closest('db-window') ?? el).contains(document.activeElement)

/**
 * Decides when the window with `el` gives what it shows its own size, `fit()`, with `give`. `shown()` is the size that it has now. A window gives its size
 * when it opens and when the user starts to work in it, and again when the window changes its size, until another window gives one.
 */
export class SharedSize {
  // The sizes that this window gave, until the size is one that another window gave. An answer to an earlier one can come late.
  private given: number[][] = []

  constructor(private el: Element, private fit: () => number[], private shown: () => number[], private give: (size: number[]) => void) {}

  /** The window opened. The hidden page that draws pictures for an agent leaves the size as the user has it. */
  open() {
    if (!window.databrowserPictures || !this.shown().length) this.write(this.fit())
  }

  /** The window has another size, or the user did something in it. */
  update() {
    const size = this.fit()
    if ((this.given.length || inUse(this.el)) && !same(size, this.given.at(-1) ?? this.shown())) this.write(size)
  }

  /** The size is `size` now. */
  changed(size: number[]) {
    if (!this.given.some(given => same(given, size))) this.given = []
  }

  private write(size: number[]) {
    this.given = [...this.given.filter(given => !same(given, size)), size]
    this.give(size)
  }
}

/**
 * An element in `el` for the output of `view`, with the size that the state `size` of the view holds. If that is not the size of `el`, the element is scaled to fit,
 * and the first click only gives the view the size of `el`. `ready` is called once, when the element has its size.
 */
export function sized(el: HTMLElement, view: View, ready: () => void): HTMLElement {
  const content = document.createElement('div')
  el.classList.add('sized')
  el.append(content)
  const fit = () => [el.clientWidth, el.clientHeight]
  const shared = new SharedSize(el, fit, () => view.state.size, size => view.write({ size }))
  let opened = false
  const place = () => {
    const [width, height] = fit()
    const [w, h]: number[] = view.state.size
    const scale = Math.min(width / w, height / h)
    const own = same([width, height], [w, h])
    Object.assign(content.style, own
      ? { width: '', height: '', transform: '' }
      : { width: `${w}px`, height: `${h}px`, transform: `translate(${(width - w * scale) / 2}px, ${(height - h * scale) / 2}px) scale(${scale})` })
    // A click that gives the window the focus arrives after the focus. It should reach nothing in the output.
    if (!own) el.classList.add('scaled')
    else if (el.classList.contains('scaled')) setTimeout(() => el.classList.toggle('scaled', !same(fit(), view.state.size)), 100)
  }
  const update = () => {
    // A window hidden by a zoomed one has no size.
    if (!el.clientWidth || !el.clientHeight || !view.state.size) return
    if (opened) return shared.update(), place()
    opened = true
    shared.open()
    place()
    ready()
  }
  view.follow(['size'], () => {
    shared.changed(view.state.size)
    if (opened) place()
    else update()
  })
  const window = el.closest('db-window') ?? el
  const used = new AbortController()
  for (const name of ['focusin', 'pointerdown', 'keydown']) window.addEventListener(name, update, { capture: true, signal: used.signal })
  const observer = new ResizeObserver(() => {
    if (el.isConnected) return update()
    observer.disconnect()
    used.abort()
  })
  observer.observe(el)
  return content
}
