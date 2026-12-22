// Fills and starts the parts of the page. The text is in index.html.
import { planets } from './planets.js'
import { choices, runs, mod, pixels, palette } from './pieces.js'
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

// Three projects, each with its script and a picture of the application.
const code = (text, ...marks) =>
  text
    .trim()
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/(#.*)$/gm, '<em>$1</em>')
    .replace(/\b(using|function|end|return|for|in)\b(?=[ ,\n)]|$)/g, '<b>$1</b>')
const projects = [
  {
    file: 'planets.jl',
    name: 'Planets',
    id: 'planets',
    text: 'In this example, the folder <code>stars</code> has one CSV file for each of 12 stars, with the brightness of the star over a month. When a planet passes in front of its star, the brightness dips. <code>process</code> takes out the slow changes that come from the star itself, and <code>analyze</code> finds two numbers from the dips that remain: the period, which is how long one orbit takes, and the radius of the planet. The data is made up.',
    alt: 'a list of 12 stars, the brightness of two of them over time and over one orbit, and all planets',
    code: `
using DataBrowser, CSV, DataFrames

project = define_project("Planets"; sources = ["stars"])

register_item!(project, :star; eager = true,
    detect  = file -> endswith(file.filename, ".csv"),
    read    = file -> (data = DataFrame(CSV.File(file.filepath)),
                       metadata = (; star = first(splitext(file.filename)))),
    process = (data, metadata) -> remove_slow_changes(data),       # your function
    analyze = (data, metadata) -> (; period = find_period(data),   # and yours
                                     radius = find_radius(data)),
    label   = (data, metadata) -> metadata[:star],
)

workspace = open_workspace(project)
open_browser(workspace)`
  },
  {
    file: 'wafer.jl',
    name: 'Wafer 7',
    id: 'wafer',
    text: 'In this example, the folder <code>dies</code> has one CSV file for each transistor on a silicon wafer, with its current at each gate voltage. The name of a file says where the transistor is, so <code>read</code> takes the column and the row from it. <code>analyze</code> finds the threshold, which is the voltage where the transistor turns on, and the ratio between its largest and smallest current. The data is made up.',
    alt: 'a list of dies, a map of the wafer coloured by threshold voltage, the current curves of four transistors, and all dies',
    code: `
using DataBrowser, CSV, DataFrames

project = define_project("Wafer 7"; sources = ["dies"])

register_item!(project, :die; eager = true,
    detect  = file -> endswith(file.filename, ".csv"),
    read    = function (file)                              # Die 03-11.csv
        column, row = parse.(Int, match(r"(\\d+)-(\\d+)", file.filename).captures)
        return (data = DataFrame(CSV.File(file.filepath)), metadata = (; column, row))
    end,
    analyze = (data, metadata) -> (; threshold = find_threshold(data),
                                     on_off = maximum(data.current) / minimum(data.current)),
    label   = (data, metadata) -> "Die $(metadata[:column])-$(metadata[:row])",
)

workspace = open_workspace(project)
open_browser(workspace)`
  },
  {
    file: 'birdsong.jl',
    name: 'Birdsong',
    id: 'birdsong',
    text: 'In this example, the folder <code>recordings</code> has a folder for each of five birds, with five songs in each. <code>read</code> loads the sound and takes the name of the bird from the folder. <code>process</code> turns the sound into a spectrogram, which shows how loud each pitch is over time. <code>analyze</code> finds the typical pitch and counts the notes in a second, which is enough to tell these birds apart. The data is made up.',
    alt: 'a list of recordings, the spectrograms of three songs, and all recordings by pitch and speed',
    code: `
using DataBrowser, DataFrames

project = define_project("Birdsong"; sources = ["recordings"])

register_item!(project, :recording; eager = true,
    detect  = file -> endswith(file.filename, ".pcm"),
    read    = file -> (data = DataFrame(; sound = read_recording(file.filepath)),
                       metadata = (; bird = basename(dirname(file.filepath)))),
    process = (data, metadata) -> spectrogram(data.sound),        # your function
    analyze = (data, metadata) -> (; pitch = find_pitch(data),    # and yours
                                     notes = count_notes(data)),
)

workspace = open_workspace(project)
open_browser(workspace)`
  }
]
const openProject = p => {
  for (const tabs of document.querySelectorAll('.tabs'))
    for (const b of tabs.children) b.setAttribute('aria-pressed', b.dataset.id === p.id)
  $('project-text').innerHTML = p.text
  $('project-code').innerHTML = code(p.code)
  $('project-picture').innerHTML = ['light', 'dark']
    .map(
      t =>
        `<img loading="lazy" class="${t}" src="figs/app-${p.id}-${t}.webp" width="3200" height="1900" alt="The desktop application with the project ${p.name}: ${p.alt}">`
    )
    .join('')
}
for (const tabs of document.querySelectorAll('.tabs')) {
  tabs.innerHTML = projects
    .map(p => `<button type="button" data-id="${p.id}">${tabs.dataset.names === 'file' ? p.file : p.name}</button>`)
    .join('')
  tabs.onclick = e => {
    const p = projects.find(p => p.id === e.target.dataset.id)
    if (p) openProject(p)
  }
}
openProject(projects[0])

// The parts of the page that react. The periods, in days, and the radii are those that `analyze` finds in the project Planets.
const PERIODS = [2.172, 1.624, 2.708, 1.932, 3.07, 1.41, 2.434, 2.924, 1.772, 2.308, 1.52, 2.584],
  RADII = [0.1032, 0.0796, 0.0895, 0.1249, 0.0575, 0.1136, 0.067, 0.0958, 0.0515, 0.1143, 0.0871, 0.0599]
choices(document)
runs($('runs'))
palette($('go'), $('here'))
mod(
  $('mod'),
  $('mod-code'),
  $('mod-state'),
  PERIODS.map((period, k) => ({ name: 'Star ' + String(k + 1).padStart(2, '0'), period, radius: RADII[k] }))
)
for (const el of document.querySelectorAll('[data-pixels]')) pixels(el)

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

planets($('planets'))
