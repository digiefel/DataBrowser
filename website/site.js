// Fills and starts the parts of the page. The text is in index.html.
import { planets } from './planets.js'
import { connected, floating, packages, pixels, script, seen, selected, transitCode } from './pieces.js'
import { examples } from './examples.js'
import { fit } from './fit.js'
import { highlight } from './highlight.js'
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

examples($('examples'))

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

$('source').querySelector('pre').textContent = transitCode
for (const code of document.querySelectorAll('[data-code]')) highlight(code)
for (const icon of document.querySelectorAll('[data-pixels]')) pixels(icon)
for (const box of document.querySelectorAll('.fit')) fit(box)
visualViewport?.addEventListener('resize', () => root.toggleAttribute('data-zoomed', visualViewport.scale > 1.02))
floating($('source'), document.querySelector('.path'))
seen($('packages'), () => packages($('packages')))

// The sections below the opening show the same stars.
planets($('planets')).then(stars => {
  const large = ['Star 01', 'Star 10', 'Star 06', 'Star 04'].map(name => stars.find(s => s.name === name))
  script($('script'), stars, large[3])
  selected($('prompt'), stars, large)
  connected($('views'), stars, large[3])
})
