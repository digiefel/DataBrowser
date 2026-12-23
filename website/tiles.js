// Views in tiles, as in DataBrowserLive: lines between them that can be dragged, and a square at each end of a line. This file
// knows nothing about what the views show. The page gives it the views and the layouts, and both can change without the other:
//
//     views  = { time: { title, hint }, … }          what its title bar shows; the hint appears under the mouse. A view without a
//                                                    `title` has no bar
//     layout = { name, when, tree }                  the first layout whose media query `when` matches is used
//     tree   = 'time'                                one view
//            | ['x', .3, tree, tree]                 two parts beside each other: the first gets 30 % of the width
//            | ['y', .5, tree, tree]                 two parts below each other
//
//     ['x', .4, 'disc', ['y', .5, 'time', 'orbit']]   ──▶   ┌──────┬───────┐
//                                                           │      │ time  │
//                                                           │ disc ├───────┤
//                                                           │      │ orbit │
//                                                           └──────┴───────┘
//
// A view that a layout leaves out is hidden. A view can also be an `element` of the page, without a title bar. A layout
// that leaves it out gives it back to the page, above the tiles. The name of the layout is in `data-layout`, for the stylesheet.
const LINE = 1 // the width of a line between two tiles, in pixels

/** Put `views` into `stage`. `changed(opened)` is called after each change of the layout, with the views that were hidden before. */
export function makeTiles(stage, views, layouts, changed) {
  const hero = stage.parentNode,
    tiles = {}
  for (const [id, { element, title, hint = '' }] of Object.entries(views)) {
    const box = element ?? document.createElement('section')
    box.dataset.view = id
    if (!element) {
      box.className = 'tile'
      box.innerHTML = `${title ? `<header><b>${title}</b><i>${hint}</i></header>` : ''}<div></div>`
      stage.append(box)
    }
    tiles[id] = { box, body: element ?? box.lastChild, rect: [0, 0, 1, 1], shown: false }
  }

  let layout = null,
    bars = [],
    order = 0
  const show = (id, x, y, w, h) => {
    const tile = tiles[id],
      { box, body } = tile,
      top = box.querySelector(':scope > header') ? 26 : 0
    Object.assign(box.style, { left: x + 'px', top: y + 'px', width: w + 'px', height: h + 'px' })
    tile.rect = [x, y + top, w, Math.max(1, h - top)]
    tile.now = true
  }
  const place = (node, x, y, w, h) => {
    if (typeof node === 'string') return show(node, x, y, w, h)
    const [dir, ratio, a, b] = node,
      bar = bars.find(q => q.node === node),
      first = Math.round((dir === 'x' ? w : h) * ratio)
    bar.box = [x, y, w, h]
    bar.el.setAttribute('aria-valuenow', Math.round(ratio * 100))
    if (dir === 'x') {
      place(a, x, y, first, h)
      place(b, x + first + LINE, y, w - first - LINE, h)
    } else {
      place(a, x, y, w, first)
      place(b, x, y + first + LINE, w, h - first - LINE)
    }
    const [left, top, width, height] = bar.line()
    Object.assign(bar.el.style, { left: left + 'px', top: top + 'px', width: width + 'px', height: height + 'px' })
    bar.ends.forEach((el, k) => {
      const x = left + (dir === 'x' ? 0 : k * width)
      el.classList.toggle('side', x <= 0 || x >= stage.clientWidth) // on the left or right side of the stage
      Object.assign(el.style, { left: x + 'px', top: top + (dir === 'x' ? k * height : 0) + 'px' })
    })
  }

  // Make the lines and the squares of a layout. `--order` is the order in which the stylesheet draws them.
  const build = node => {
    if (typeof node === 'string') {
      tiles[node].box.style.setProperty('--order', order)
      return
    }
    const el = document.createElement('div'),
      bar = { node, el, box: [0, 0, 1, 1] },
      across = node[0] === 'x'
    bars.push(bar)
    stage.append(el)
    bar.line = () => {
      const [x, y, w, h] = bar.box,
        first = Math.round((across ? w : h) * node[1])
      return across ? [x + first, y, LINE, h] : [x, y + first, w, LINE]
    }
    el.className = 'split ' + node[0]
    el.tabIndex = 0
    el.style.setProperty('--order', order)
    for (const [k, v] of Object.entries({
      role: 'separator',
      'aria-label': 'Resize the views',
      'aria-orientation': across ? 'vertical' : 'horizontal'
    }))
      el.setAttribute(k, v)
    const set = ratio => {
      node[1] = Math.min(0.88, Math.max(0.12, ratio))
      arrange()
    }
    bar.follow = e => {
      const s = stage.getBoundingClientRect(),
        [x, y, w, h] = bar.box
      set(across ? (e.clientX - s.left - x) / w : (e.clientY - s.top - y) / h)
    }
    const drags = (el, start) => {
      let moved = []
      el.onpointerdown = e => {
        el.setPointerCapture(e.pointerId)
        e.preventDefault()
        moved = start()
      }
      el.onpointermove = e => {
        if (el.hasPointerCapture(e.pointerId)) for (const b of moved) b.follow(e)
      }
    }
    drags(el, () => [bar])
    // A square moves its line, and also the line that it ends on.
    bar.ends = [0, 1].map(k => {
      const end = document.createElement('b')
      end.className = 'corner'
      end.style.setProperty('--order', order + k * 0.8)
      stage.append(end)
      drags(end, () => {
        const [x, y, w, h] = bar.line(),
          px = across ? x : x + k * w,
          py = across ? y + k * h : y
        return [
          ...bars.filter(b => {
            const [a, c, d, f] = b.line()
            return b.node[0] !== node[0] && px >= a - 2 && px <= a + d + 2 && py >= c - 2 && py <= c + f + 2
          }),
          bar
        ]
      })
      return end
    })
    el.onkeydown = e => {
      const step = { ArrowLeft: -0.03, ArrowUp: -0.03, ArrowRight: 0.03, ArrowDown: 0.03 }[e.key]
      if (step) {
        e.preventDefault()
        set(node[1] + step)
      }
    }
    order++
    build(node[2])
    build(node[3])
  }

  const arrange = () => {
    if (!stage.clientWidth) return
    const next = layouts.find(l => !l.when || matchMedia(l.when).matches)
    if (layout !== next) {
      for (const el of stage.querySelectorAll('.split, .corner')) el.remove()
      layout = next
      bars = []
      order = 0
      hero.dataset.layout = layout.name
      const used = JSON.stringify(layout.tree)
      for (const [id, { box, body }] of Object.entries(tiles))
        if (box === body) {
          box.removeAttribute('style')
          used.includes(`"${id}"`) ? stage.append(box) : stage.before(box)
        }
      build(layout.tree)
    }
    for (const tile of Object.values(tiles)) tile.now = false
    place(layout.tree, 0, 0, stage.clientWidth, stage.clientHeight)
    const opened = Object.keys(tiles).filter(id => tiles[id].now && !tiles[id].shown)
    for (const tile of Object.values(tiles)) {
      tile.shown = tile.now
      if (tile.box !== tile.body) tile.box.hidden = !tile.shown
    }
    changed(opened)
  }
  new ResizeObserver(arrange).observe(stage)
  return {
    /** The part of the page below the title bar of a view. */
    body: id => tiles[id].body,
    /** [left, top, width, height] of that part in the stage, or `null` when the view is hidden. */
    rect: id => (tiles[id].shown ? tiles[id].rect : null),
    title(id, text) {
      tiles[id].box.querySelector('header b').textContent = text
    },
    /** The place of a view in the order in which the layout is drawn. */
    order: id => +tiles[id].box.style.getPropertyValue('--order'),
    arrange
  }
}

/** The place of the mouse or of a finger over `body`, from 0 to 1 in each direction, y downwards.
    `at(x, y, event)` is called while the mouse is over it, or while a finger moves along it, and `left()` afterwards.
    A finger that moves up or down scrolls the page instead. Unless `grabs(x, y)` says that it holds something: then it stays with it. */
export function follow(body, { at, left, down, up, grabs = () => false }) {
  const share = e => {
    const s = body.getBoundingClientRect()
    return [(e.clientX - s.left) / s.width, (e.clientY - s.top) / s.height]
  }
  let start = null,
    holding = false // where a finger came down, until it is clear that it doesn't scroll
  body.onpointerdown = e => {
    const place = share(e)
    holding = grabs(...place)
    if (e.pointerType !== 'mouse' && !holding) {
      start = [e.clientX, e.clientY]
      return
    }
    body.setPointerCapture(e.pointerId)
    start = null
    down?.(...place, e, holding)
    at(...place, e)
  }
  body.onpointermove = e => {
    if (start) {
      if (Math.abs(e.clientX - start[0]) < 7) return
      start = null
      body.setPointerCapture(e.pointerId)
      down?.(...share(e), e, false)
    }
    at(...share(e), e)
  }
  body.onpointerup = e => {
    if (start) {
      start = null
      down?.(...share(e), e, false)
      at(...share(e), e)
    } // a tap
    up?.(e)
    if (e.pointerType !== 'mouse') left(e)
  }
  body.onpointerleave = body.onpointercancel = e => {
    start = null
    if (e.type === 'pointercancel') up?.(e)
    left(e)
  }
  body.addEventListener(
    'touchstart',
    e => {
      if (e.touches.length === 1 && grabs(...share(e.touches[0]))) e.preventDefault()
    },
    { passive: false }
  )
}
