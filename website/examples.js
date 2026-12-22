// The section "Look through your data": pictures of the application with three projects. When the mouse is on one of the underlined
// words, the word points at a part of the picture. A click on the name of a bird plays its song, and the 3D view of the wafer runs
// on the page.
//
//     a word with data-at="17 3 41 50" ──▶ the part of the picture 17 % from the left, 3 % from the top, 41 % wide, 50 % high
import { still } from './pieces.js'
import { frame } from './frame.js'
import { DIES, WAFER } from './wafer.js'

// The times are medians of eight openings without saved results, on Linux with 4 threads, after Julia had compiled the functions of
// the script.
const EXAMPLES = [
  {
    id: 'wafer',
    name: 'Wafer',
    note: '97 files, read and analysed in 0.1 s',
    alt: 'A list of chips, a map of the wafer coloured by threshold voltage, the wafer in 3D, all chips in one plot, and the current of four chips',
    text: `Each file has <a data-at="58.6 56.6 41.3 40.4">the current through one chip</a> at different voltages. The script finds
      <a data-at="17.1 3.4 41.3 49.7">the voltage at which the chip turns on</a>, and how much current leaks while it is off.
      <a data-at="58.6 3.4 41.3 49.7">Six chips leak</a>, all in one line, which shows best in a view written in HTML.`,
    live: { at: [58.55, 3.29, 41.45, 49.87], title: 'The wafer in 3D: the chips that leak are higher' }
  },
  {
    id: 'planets',
    name: 'Planets',
    note: '12 files, read and analysed in 0.5 s',
    alt: 'A list of 12 stars, the brightness of two of them over time and over one orbit, and all planets',
    text: `Each file has <a data-at="17.1 3.4 82.8 44.9">the brightness of one star</a>, which drops a little each time a planet passes in
      front of it. The script finds how long an orbit takes, and lays <a data-at="17.1 51.9 41.3 45.1">all orbits on top of each other</a>.
      The depth of the dip gives <a data-at="58.6 51.9 41.3 45.1">the size of the planet</a>.`
  },
  {
    id: 'birdsong',
    name: 'Birdsong',
    note: '25 files, read and analysed in 0.7 s',
    alt: 'A list of recordings, the spectrograms of three songs, and all recordings by pitch and speed',
    text: `Each file is a recording of one bird. Listen to a <a data-at="21.3 8.9 37.5 25.1" data-song="blackbird">blackbird</a>, a
      <a data-at="21.3 36.5 37.5 25.1" data-song="tit">great tit</a> or a <a data-at="21.3 64.1 37.5 25.1" data-song="robin">robin</a>.
      The script finds the pitch and the speed of each song, and <a data-at="66.8 3.4 33.1 93.6">the two together</a> tell the birds
      apart.`
  }
]

export function examples(el) {
  const [tabs, text, picture] = el.children
  // The word that points now, the word that the mouse asks for, and the wait before the second becomes the first.
  let pointed, wanted, timer

  /** Return the place nearest to the middle of the box `word` where a line down passes between the words of the lines below. */
  const gap = word => {
    const middle = (word.left + word.right) / 2,
      below = [],
      walk = document.createTreeWalker(text, NodeFilter.SHOW_TEXT),
      range = document.createRange()
    while (walk.nextNode())
      for (const { index, 0: letters } of walk.currentNode.data.matchAll(/\S+/g)) {
        range.setStart(walk.currentNode, index)
        range.setEnd(walk.currentNode, index + letters.length)
        below.push(...[...range.getClientRects()].filter(r => r.top > word.top + 8))
      }
    for (let d = 0; d < (word.right - word.left) / 2; d++)
      for (const x of [middle - d, middle + d]) if (!below.some(r => x > r.left - 1.5 && x < r.right + 1.5)) return x
    return middle
  }

  /** Point at the part of the picture that belongs to the word `link`, or at nothing. */
  const point = link => {
    if (link === pointed) return
    pointed = link
    for (const old of el.querySelectorAll('.point, .links')) old.remove()
    text.querySelector('.pointing')?.classList.remove('pointing')
    if (!link) return
    link.classList.add('pointing')
    const [x, y, w, h] = link.dataset.at.split(' ').map(Number),
      box = document.createElement('div')
    box.className = link.dataset.song ? 'point song' : 'point'
    box.style.cssText = `left:${x}%;top:${y}%;width:${w}%;height:${h}%`
    picture.firstChild.append(box)
    // On a phone, the picture is wider than the screen.
    if (picture.scrollWidth > picture.clientWidth)
      picture.scrollTo({ left: ((x + w / 2) / 100) * picture.scrollWidth - picture.clientWidth / 2, behavior: still.matches ? 'auto' : 'smooth' })
    // The line goes from the word down to the picture, along the top of the picture, and down to the part.
    const at = el.getBoundingClientRect(),
      word = [...link.getClientRects()].at(-1),
      part = box.getBoundingClientRect(),
      start = gap(word),
      from = Math.round(start - at.left),
      to = Math.round(Math.min(part.right - 20, Math.max(part.left + 20, start)) - at.left),
      turn = Math.round(picture.getBoundingClientRect().top - 8 - at.top)
    el.insertAdjacentHTML(
      'beforeend',
      `<svg class="links" aria-hidden="true"><path pathLength="1" d="M${from} ${word.bottom + 4 - at.top}V${turn}H${to}V${part.top - at.top}"/></svg>`
    )
  }

  // The mouse can leave the word and go to the part of the picture. So the word also points while the mouse is on that part, or on
  // the way there:
  //
  //           ┌──────┐
  //           │ word │
  //          ╱└──────┘ ╲
  //         ╱           ╲
  //     ┌──────────────────┐
  //     │ part             │
  //     └──────────────────┘
  const reaches = (x, y) => {
    const part = picture.querySelector('.point').getBoundingClientRect()
    // A word that starts on one line and ends on the next has two boxes.
    for (const word of pointed.getClientRects())
      for (let t = 0; t <= 1; t += 0.02) {
        const between = side => word[side] + (part[side] - word[side]) * t
        if (x > between('left') - 5 && x < between('right') + 5 && y > between('top') - 5 && y < between('bottom') + 5) return true
      }
    return false
  }

  /** Point at the word `link`, or at nothing, if the mouse still asks for it after a moment. A song keeps its word until it ends. */
  const ask = link => {
    if (link === wanted) return
    wanted = link
    clearTimeout(timer)
    timer = setTimeout(settle, pointed ? 150 : 50)
  }
  const settle = () => playing || point(wanted)
  const choose = link => {
    clearTimeout(timer)
    wanted = link
    if (link.dataset.song) return sing(link, picture, () => point(link), settle)
    silence()
    point(link)
  }

  const show = example => {
    silence()
    ask()
    point()
    tabs.innerHTML =
      EXAMPLES.map(e => `<button type="button" data-id="${e.id}" aria-pressed="${e === example}">${e.name}</button>`).join('') +
      `<span>${example.note}</span>`
    text.innerHTML = example.text
    for (const link of text.querySelectorAll('a')) {
      link.tabIndex = 0
      if (link.dataset.song) link.setAttribute('role', 'button')
    }
    picture.innerHTML = `<div>${['light', 'dark']
      .map(look => `<img loading="lazy" class="${look}" src="figs/app-${example.id}-${look}.webp" width="3200" height="1900" alt="${example.alt}">`)
      .join('')}</div>`
    if (example.live) {
      const [x, y, w, h] = example.live.at,
        table = DIES.map(([column, row, threshold, leakage]) => ({ column, row, threshold, leakage: 10 ** leakage })),
        { view } = frame(WAFER, example.live.title, { 'view/map/input/items': { table } })
      view.style.cssText = `left:${x}%;top:${y}%;width:${w}%;height:${h}%`
      picture.firstChild.append(view)
    }
  }

  tabs.onclick = e => {
    const example = EXAMPLES.find(x => x.id === e.target.dataset.id)
    if (!example) return
    show(example)
    tabs.querySelector('[aria-pressed="true"]').focus({ preventScroll: true })
  }
  el.onpointermove = el.onpointerover = e => ask(e.target.closest('#examples a') ?? (pointed && reaches(e.clientX, e.clientY) ? pointed : undefined))
  el.onpointerleave = e => e.pointerType === 'mouse' && ask()
  text.addEventListener('focusin', e => ask(e.target))
  text.addEventListener('focusout', () => el.matches(':hover') || ask())
  el.addEventListener('click', e => {
    const link = e.target.closest('.point') ? pointed : e.target.closest('#examples a')
    if (link) choose(link)
  })
  text.onkeydown = e => {
    if (e.key !== 'Enter' && e.key !== ' ') return
    e.preventDefault()
    e.target.click()
  }
  show(EXAMPLES[0])
}

/* ---------- The songs ---------- */
// Each note of a song: when it starts and how long it takes, in seconds, its pitch at the start and at the end, in Hz, how loud it is,
// and how far its pitch wobbles. The recordings of the project were made from the same notes, with the same formula.
const SECONDS = 4
const SONGS = {
  blackbird: [
    [0.2, 0.375, 2265, 1888, 1, 60], [0.593, 0.304, 2410, 2991, 1, 60], [1.069, 0.286, 2451, 3288, 1, 60], [1.465, 0.347, 1746, 1277, 1, 60],
    [1.849, 0.372, 1622, 1615, 1, 60], [2.312, 0.326, 1662, 1550, 1, 60], [2.738, 0.391, 1879, 1839, 1, 60], [3.164, 0.264, 2014, 1940, 1, 60],
    [3.4, 0.05, 4041, 4200, 0.4, 0], [3.47, 0.05, 4526, 4200, 0.4, 0], [3.54, 0.05, 5060, 4200, 0.4, 0], [3.61, 0.05, 4160, 4200, 0.4, 0],
    [3.68, 0.05, 3350, 4200, 0.4, 0], [3.75, 0.05, 4988, 4200, 0.4, 0]
  ],
  tit: [0.2, 0.62, 1.04, 1.46, 1.88, 2.3, 2.72, 3.14, 3.56].flatMap(t => [[t, 0.13, 6237, 6033, 1, 0], [t + 0.19, 0.16, 4192, 4090, 1, 0]]),
  robin: [
    [0.15, 0.132, 4155, 4220, 0.64, 132], [0.348, 0.162, 6342, 8742, 0.68, 242], [0.546, 0.116, 3540, 3103, 0.87, 2], [0.736, 0.117, 3210, 2037, 0.76, 191],
    [0.931, 0.065, 5676, 4467, 0.92, 124], [1.075, 0.119, 5931, 5959, 0.79, 272], [1.234, 0.085, 4261, 2932, 0.77, 267], [1.343, 0.144, 4221, 3121, 0.78, 159],
    [1.558, 0.136, 4400, 2310, 0.89, 252], [1.768, 0.208, 4424, 4533, 0.76, 321], [1.997, 0.113, 5833, 7952, 0.91, 312], [2.135, 0.119, 3146, 2469, 0.69, 343],
    [2.332, 0.066, 3328, 5937, 0.82, 278], [2.471, 0.138, 4542, 4398, 0.61, 265], [2.651, 0.136, 4536, 3379, 0.76, 243], [2.841, 0.079, 3310, 1897, 0.9, 66],
    [2.944, 0.105, 6279, 4093, 0.65, 290], [3.124, 0.14, 2705, 3329, 0.75, 103], [3.286, 0.094, 6390, 4125, 0.74, 89], [3.454, 0.096, 4593, 5738, 0.81, 297],
    [3.608, 0.06, 4072, 5008, 0.68, 197]
  ]
}
let context, playing
const silence = () => {
  if (!playing) return
  playing.sound.onended = null
  playing.sound.stop()
  playing.line.remove()
  playing.link.classList.remove('playing')
  playing = undefined
}
/** Play the song of the word `link`, with a line that moves over its spectrogram, and call `ended` when it ends. A second call stops it. */
function sing(link, picture, point, ended) {
  const again = playing?.link === link
  silence()
  point()
  if (again) return
  context ??= new AudioContext()
  context.resume()
  const rate = context.sampleRate,
    buffer = context.createBuffer(1, SECONDS * rate, rate),
    samples = buffer.getChannelData(0)
  for (const [at, long, from, to, loud, wobble] of SONGS[link.dataset.song]) {
    const first = Math.round(at * rate),
      n = Math.round(long * rate)
    let phase = 0
    for (let i = 0; i < n && first + i < samples.length; i++) {
      const u = i / n
      phase += (2 * Math.PI * (from + (to - from) * u + wobble * Math.sin(2 * Math.PI * 28 * u * long))) / rate
      samples[first + i] += 0.2 * loud * Math.sin(Math.PI * u) ** 0.6 * (Math.sin(phase) + 0.18 * Math.sin(2 * phase))
    }
  }
  const sound = new AudioBufferSourceNode(context, { buffer })
  sound.connect(context.destination)
  sound.start()
  link.classList.add('playing')
  const line = document.createElement('i')
  picture.querySelector('.point').append(line)
  line.animate({ left: ['0%', '100%'] }, { duration: 1000 * SECONDS, fill: 'forwards' })
  playing = { link, sound, line }
  sound.onended = () => {
    silence()
    ended()
  }
}
