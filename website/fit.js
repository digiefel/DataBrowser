// On a narrow page, a group of views keeps the layout of a larger window, and shows smaller, as in a picture of the application.
// A visitor who wants to read it zooms the page. The stylesheet gives the least width of each group in `--fit`:
//
//     --fit: 760px, and the page has room for 760px or more       the page has room for 380px
//     ┌──────────────────────────────────────┐                    ┌──────────────────┐
//     │ views, in their own size             │                    │ the same views,  │
//     │                                      │                    │ half as large    │
//     └──────────────────────────────────────┘                    └──────────────────┘

/** Keep the only child of `box` at least as wide as its `--fit`, and scale it down to the width of `box`. */
export function fit(box) {
  const views = box.firstElementChild
  const place = () => {
    const least = parseFloat(getComputedStyle(views).getPropertyValue('--fit')),
      scale = box.clientWidth / least,
      small = scale < 1
    views.style.width = small ? `${least}px` : ''
    views.style.transform = small ? `scale(${scale})` : ''
    // The page still gives a scaled element the room of its own size.
    box.style.height = small ? `${views.offsetHeight * scale}px` : ''
  }
  const sizes = new ResizeObserver(place)
  sizes.observe(box)
  sizes.observe(views)
}

/** How large `el` shows, relative to its own size: 0.5 if it is half as large. */
export const scaleOf = el => el.getBoundingClientRect().width / el.offsetWidth
