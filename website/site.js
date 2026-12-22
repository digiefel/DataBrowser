// Fills and starts the parts of the page. The text is in index.html.
import { planets } from './planets.js'
import { connected, packages, pixels, script, seen, selected, transitCode } from './pieces.js'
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

// The examples: pictures of the application, and the time that DataBrowser took to read and analyse their files. The times are
// medians of eight openings without saved results, on Linux with 4 threads, after Julia had compiled the functions of the script.
const EXAMPLES = [
  { id: 'wafer', name: 'Wafer', note: '97 files, read and analysed in 0.1 s', alt: 'A list of chips, a map of the wafer coloured by threshold voltage, and the current curves of four selected chips' },
  { id: 'planets', name: 'Planets', note: '12 files, read and analysed in 0.5 s', alt: 'A list of 12 stars, the brightness of two of them over time and over one orbit, and all planets' },
  { id: 'birdsong', name: 'Birdsong', note: '25 files, read and analysed in 0.7 s', alt: 'A list of recordings, the spectrograms of three songs, and all recordings by pitch and speed' }
]
const show = example => {
  const [tabs, picture] = $('examples').children
  tabs.innerHTML =
    EXAMPLES.map(e => `<button type="button" data-id="${e.id}" aria-pressed="${e === example}">${e.name}</button>`).join('') +
    `<span>${example.note}</span>`
  picture.innerHTML = ['light', 'dark']
    .map(look => `<img loading="lazy" class="${look}" src="figs/app-${example.id}-${look}.webp" width="3200" height="1900" alt="${example.alt}">`)
    .join('')
}
$('examples').onclick = e => {
  const example = EXAMPLES.find(x => x.id === e.target.dataset.id)
  if (!example) return
  show(example)
  $('examples').querySelector('[aria-pressed="true"]').focus({ preventScroll: true })
}
show(EXAMPLES[0])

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

document.querySelector('.source pre').textContent = transitCode
for (const code of document.querySelectorAll('[data-code]')) highlight(code)
for (const icon of document.querySelectorAll('[data-pixels]')) pixels(icon)
seen($('packages'), () => packages($('packages')))

// The sections below the opening show the same stars.
planets($('planets')).then(stars => {
  const large = ['Star 01', 'Star 10', 'Star 06', 'Star 04'].map(name => stars.find(s => s.name === name))
  script($('script'), stars, large[3])
  selected($('prompt'), stars, large)
  connected($('views'), stars, large[3])
})
