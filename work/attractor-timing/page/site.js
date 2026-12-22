// The drafts of the three home pages in one document: the hash chooses which one shows.
import { planets } from './planets.js'
import { attractor } from './attractor.js'
const $ = id => document.getElementById(id), root = document.documentElement

// The first script of index.html sets the theme. The button changes it, and the reader's choice is kept.
$('theme').onclick = () => { root.dataset.look = root.dataset.look === 'dark' ? 'light' : 'dark'; try { localStorage.setItem('look', root.dataset.look) } catch {} }
const changed = () => dispatchEvent(new Event('themechange'))
new MutationObserver(changed).observe(root, { attributeFilter: ['data-look'] })

// DataBrowser: three projects, each with its script and a picture of the application.
const code = (text, ...marks) => text.trim().replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/(#.*)$/gm, '<em>$1</em>').replace(/\b(using|function|end|return|for|in)\b(?=[ ,\n)]|$)/g, '<b>$1</b>')
const projects = [{
  file: 'planets.jl', name: 'Planets', id: 'planets',
  text: 'In this example, the folder <code>stars</code> has one CSV file for each of 12 stars, with the brightness of the star over a month. When a planet passes in front of its star, the brightness dips. <code>process</code> takes out the slow changes that come from the star itself, and <code>analyze</code> finds two numbers from the dips that remain: the period, which is how long one orbit takes, and the radius of the planet. The data is made up.',
  alt: 'a list of 12 stars, the brightness of two of them over time and over one orbit, and all planets',
  code: `
using DataBrowser, CSV, DataFrames

project = define_project("Planets"; sources = ["stars"])

register_item!(project, :star;
    detect  = file -> endswith(file.filename, ".csv"),
    read    = file -> (data = DataFrame(CSV.File(file.filepath)),
                       metadata = (; star = first(splitext(file.filename)))),
    process = (data, metadata) -> remove_slow_changes(data),       # your function
    analyze = (data, metadata) -> (; period = find_period(data),   # and yours
                                     radius = find_radius(data)),
    label   = (data, metadata) -> metadata[:star],
)

workspace = open_workspace(project)
open_browser(workspace)`,
}, {
  file: 'wafer.jl', name: 'Wafer 7', id: 'wafer',
  text: 'In this example, the folder <code>dies</code> has one CSV file for each transistor on a silicon wafer, with its current at each gate voltage. The name of a file says where the transistor is, so <code>read</code> takes the column and the row from it. <code>analyze</code> finds the threshold, which is the voltage where the transistor turns on, and the ratio between its largest and smallest current. The data is made up.',
  alt: 'a list of dies, a map of the wafer coloured by threshold voltage, the current curves of four transistors, and all dies',
  code: `
using DataBrowser, CSV, DataFrames

project = define_project("Wafer 7"; sources = ["dies"])

register_item!(project, :die;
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
open_browser(workspace)`,
}, {
  file: 'birdsong.jl', name: 'Birdsong', id: 'birdsong',
  text: 'In this example, the folder <code>recordings</code> has a folder for each of five birds, with five songs in each. <code>read</code> loads the sound and takes the name of the bird from the folder. <code>process</code> turns the sound into a spectrogram, which shows how loud each pitch is over time. <code>analyze</code> finds the typical pitch and counts the notes in a second, which is enough to tell these birds apart. The data is made up.',
  alt: 'a list of recordings, the spectrograms of three songs, and all recordings by pitch and speed',
  code: `
using DataBrowser, DataFrames

project = define_project("Birdsong"; sources = ["recordings"])

register_item!(project, :recording;
    detect  = file -> endswith(file.filename, ".pcm"),
    read    = file -> (data = DataFrame(; sound = read_recording(file.filepath)),
                       metadata = (; bird = basename(dirname(file.filepath)))),
    process = (data, metadata) -> spectrogram(data.sound),        # your function
    analyze = (data, metadata) -> (; pitch = find_pitch(data),    # and yours
                                     notes = count_notes(data)),
)

workspace = open_workspace(project)
open_browser(workspace)`,
}]
const openProject = p => {
  for (const tabs of document.querySelectorAll('.tabs')) for (const b of tabs.children) b.setAttribute('aria-pressed', b.dataset.id === p.id)
  $('project-text').innerHTML = p.text; $('project-code').innerHTML = code(p.code)
  $('project-picture').innerHTML = ['light', 'dark'].map(t => `<img loading="lazy" class="${t}" src="figs/app-${p.id}-${t}.webp" width="3200" height="1900" alt="The desktop application with the project ${p.name}: ${p.alt}">`).join('')
}
for (const tabs of document.querySelectorAll('.tabs')) {
  tabs.innerHTML = projects.map(p => `<button type="button" data-id="${p.id}">${tabs.dataset.names === 'file' ? p.file : p.name}</button>`).join('')
  tabs.onclick = e => { const p = projects.find(p => p.id === e.target.dataset.id); if (p) openProject(p) }
}
openProject(projects[0])

// Grafico: the plot at the top. Each part that switches on and off is one digit in the names of the figures.
const on = [1, 1, 1, 0]
const part = (kind, text, k, more = '') => k === undefined ? `<span class="${more}" style="--kind:var(--${kind})">${text}</span>` : `<button type="button" class="${more}" style="--kind:var(--${kind})" data-k="${k}">${text}</button>`
$('terms').innerHTML = part('data', 'data(trees) *') + part('map', 'mapping(:diameter, :height) *') + part('map', 'mapping(color = binned(:species)) *', 2) + part('map', 'mapping(col = :site) *', 3)
  + part('draw', '(visual(Scatter) +', 0) + part('draw', '&nbsp;visual(Smooth))', 1)
const show = () => {
  for (const b of $('terms').querySelectorAll('button')) b.setAttribute('aria-pressed', !!on[b.dataset.k])
  $('figure').innerHTML = ['light', 'dark'].map(t => `<img loading="lazy" class="${t}" src="figs/trees-${on.join('')}-${t}.svg" alt="The height of trees against their diameter">`).join('')
}
$('terms').onclick = e => {
  const b = e.target.closest('button'); if (!b) return
  const k = +b.dataset.k; on[k] = 1 - on[k]
  if (!on[0] && !on[1]) on[1 - k] = 1 // a plot needs one of the two visuals
  show()
}
show()
$('signs').innerHTML = [
  ['data', 'M50 4V96M10 27L90 73M10 73L90 27', 'times', 'data(trees) * mapping(:diameter, :height) * visual(Scatter)', 'Join the parts of one plot.'],
  ['draw', 'M50 4V96M4 50H96', 'plus', 'visual(Scatter) + visual(Smooth)', 'Draw two layers on the same axes.'],
  ['map', 'M50 0V100', 'beside', 'points | bars', 'Put two plots side by side.'],
  ['both', 'M24 100L76 0', 'over', 'points / bars', 'Put one plot above another.'],
].map(([kind, sign, file, code, text]) => `<figure style="--kind:var(--${kind})"><svg viewBox="0 0 100 100" aria-hidden="true"><path d="${sign}"/></svg><h3>${text}</h3><code>${code}</code><img loading="lazy" src="figs/sign-${file}.svg" alt=""></figure>`).join('')
$('plates').innerHTML = [
  ['charges', 6, 'The electric field of three charges', '#0b0f19', 420], ['weather', 6, 'A weather map, drawn with marks', '#f7f4ec', 420],
  ['periodic', 8, 'The periodic table, ranked by melting point', '#0b0f19', 460], ['antenna', 4, 'The beam of an antenna array', '#0b0f19', 460],
  ['attractor', 4, 'Two million points of an attractor', '#fff', 340], ['earthquakes', 4, 'How faults moved under a subduction zone', '#fff', 340], ['feynman', 4, 'A Feynman diagram', '#fff', 340],
].map(([file, w, text, bg, h]) => `<figure style="--w:${w};--bg:${bg};--h:${h}px"><img loading="lazy" src="figs/${file}.webp" alt="${text}"><figcaption>${text}</figcaption></figure>`).join('')

$('swatches').innerHTML = [['DataBrowser', '#2563eb', '#fff'], ['', '#6aa5ff', '#111'], ['The star', '#ffa43d', '#111'], ['Grafico: data', '#f0e442', '#111'], ['mapping', '#56b4e9', '#111'], ['visual', '#ff7a2e', '#111'], ['signs', '#cc79a7', '#111'], ['WgpuMakie', '#17171b', '#fff']]
  .map(([name, color, ink]) => `<div style="background:${color};color:${ink}">${name}<br>${color}</div>`).join('')

for (const b of document.querySelectorAll('.copy')) b.onclick = async () => {
  try { await navigator.clipboard.writeText(b.parentNode.querySelector('pre').textContent); b.textContent = 'Copied' } catch { b.textContent = 'Not copied' }
  setTimeout(() => { b.textContent = 'Copy' }, 1500)
}

// The words of the first sentences appear one after the other when the page of DataBrowser or of WgpuMakie opens. `--k` is the place of each one.
const words = (node, k = 0) => {
  for (const child of [...node.childNodes]) {
    if (child.nodeType !== Node.TEXT_NODE) { k = words(child, k); continue }
    child.replaceWith(...child.data.split(/(\s+)/).filter(Boolean).map(w => { if (!w.trim()) return w; const el = document.createElement('span'); el.className = 'word'; el.style.setProperty('--k', k++); el.textContent = w; return el }))
  }
  return k
}
for (const lead of document.querySelectorAll('.intro .lead, .over .lead')) words(lead)

// The hash is the name of a site, or the id of a part of one.
const repositories = { databrowser: 'DataBrowser', grafico: 'Grafico', wgpumakie: 'WgpuMakie', design: 'DataBrowser' }
const start = { databrowser: () => planets($('planets')), wgpumakie: () => attractor($('attractor')) }
const route = () => {
  const target = location.hash.slice(1), home = $(target)?.closest('main')?.id.slice(2)
  const site = target in repositories ? target : home ?? 'databrowser', before = document.body.dataset.site
  for (const main of document.querySelectorAll('main')) main.hidden = main.id !== 'p-' + site
  document.body.dataset.site = site
  $('github').href = 'https://github.com/digiefel/' + repositories[site]
  for (const a of document.querySelectorAll('nav a')) a.hash === '#' + site ? a.setAttribute('aria-current', 'page') : a.removeAttribute('aria-current')
  start[site]?.(); delete start[site]
  if (home) $(target).closest('section').scrollIntoView(); else if (before !== site) scrollTo(0, 0)
  if (before !== site) changed()
}
addEventListener('hashchange', route); route()
