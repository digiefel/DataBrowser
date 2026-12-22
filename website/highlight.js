// Colours for the code on the page. The text of a page element becomes a list of spans, whose class says what the text is:
//
//     days = 1.0   ──▶   days <span class="op">=</span> <span class="number">1.0</span>
//
// The colours are in site.css, under "Code".

// What a piece of code can be, in the order in which the patterns are tried.
const JULIA = [
  ['comment', /#.*/],
  ['string', /r?"(?:\\.|[^"\\])*"/],
  ['symbol', /(?<![\w\])}:]):[a-z_]\w*/],
  ['keyword', /@\w+|\b(?:using|import|function|return|begin|end|do|for|in|if|else|let|const|struct)\b/],
  ['number', /\b\d+(?:\.\d+)?(?:e[+-]?\d+)?\b|\bπ\b/],
  ['function', /[A-Za-z_]\w*!?(?=\.?\()/],
  ['type', /\b[A-Z]\w*\b/],
  ['op', /[-+*/^=<>|&!~.:÷]+(?!\w*")/]
]
const HTML = [
  ['comment', /\/\/ .*|<!--.*?-->/],
  ['string', /`[^`]*`|'[^'\n]*'|"[^"\n]*"/],
  ['keyword', /<\/?[a-z!]\w*|\b(?:const|let|function|async|await|for|of|if|return)\b/],
  ['number', /#[0-9a-f]{6}\b|\b\d+(?:\.\d+)?(?:vw|vh)?\b/],
  ['function', /[A-Za-z_]\w*(?=\()/],
  ['type', /\b[A-Z]\w*\b/],
  ['op', /[-+*/=<>|&!?:]+/]
]
const LANGUAGES = { julia: JULIA, html: HTML }

/** Return `text` as a list of nodes, coloured as code in `language`. */
export function colored(text, language) {
  const kinds = LANGUAGES[language],
    pattern = new RegExp(kinds.map(([, p]) => `(${p.source})`).join('|'), 'g'),
    nodes = []
  let end = 0
  for (const found of text.matchAll(pattern)) {
    const span = document.createElement('span')
    span.className = kinds[found.slice(1).findIndex(x => x !== undefined)][0]
    span.textContent = found[0]
    nodes.push(text.slice(end, found.index), span)
    end = found.index + found[0].length
  }
  return [...nodes, text.slice(end)]
}

/** Colour the code in `el`. Elements inside it, such as buttons, stay, and the text of `b`, `button` and `output` keeps its colour. */
export function highlight(el) {
  const { code: language } = el.dataset,
    walk = document.createTreeWalker(el, NodeFilter.SHOW_TEXT, node =>
      node.parentNode.closest('b, button, output, .result') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT
    ),
    texts = []
  while (walk.nextNode()) texts.push(walk.currentNode)
  for (const text of texts) text.replaceWith(...colored(text.data, language))
  if ('numbers' in el.dataset) {
    const numbers = document.createElement('span')
    numbers.className = 'numbers'
    numbers.setAttribute('aria-hidden', 'true')
    const first = Number(el.dataset.numbers || 1)
    numbers.textContent = Array.from({ length: el.textContent.split('\n').length }, (_, i) => first + i).join('\n')
    el.prepend(numbers)
  }
}
