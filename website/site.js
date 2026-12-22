// Fills and starts the parts of the page. The text is in index.html.
import { planets } from './planets.js'
import { script, selected, transit } from './pieces.js'
const $ = id => document.getElementById(id),
  root = document.documentElement

// The button at the end of the page changes the theme, and the reader's choice is kept. The three websites share it, because
// they have the same address up to the name of the package.
$('theme').onclick = () => {
  root.dataset.look = root.dataset.look === 'dark' ? 'light' : 'dark'
  try {
    localStorage.setItem('look', root.dataset.look)
  } catch {}
}
new MutationObserver(() => dispatchEvent(new Event('themechange'))).observe(root, { attributeFilter: ['data-look'] }) // the live figure takes its colours again

for (const b of document.querySelectorAll('.copy'))
  b.onclick = async () => {
    try {
      await navigator.clipboard.writeText(b.parentNode.querySelector('pre').textContent)
      b.textContent = 'Copied'
    } catch {
      b.textContent = 'Not copied'
    }
    setTimeout(() => {
      b.textContent = 'Copy'
    }, 1500)
  }

// The words of the first sentences appear one after the other when the page opens. `--k` is the place of each one.
const words = (node, k = 0) => {
  for (const child of [...node.childNodes]) {
    if (child.nodeType !== Node.TEXT_NODE) {
      k = words(child, k)
      continue
    }
    child.replaceWith(
      ...child.data
        .split(/(\s+)/)
        .filter(Boolean)
        .map(w => {
          if (!w.trim()) return w
          const el = document.createElement('span')
          el.className = 'word'
          el.style.setProperty('--k', k++)
          el.textContent = w
          return el
        })
    )
  }
  return k
}
words(document.querySelector('.lead'))

// The sections below the opening show the same stars.
planets($('planets')).then(stars => {
  const large = ['Star 01', 'Star 10', 'Star 06', 'Star 04'].map(name => stars.find(s => s.name === name))
  script($('script'), large[3])
  selected($('prompt'), stars, large)
  transit($('transit'), large[3])
})
