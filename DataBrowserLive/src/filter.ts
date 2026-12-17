// The filter of a tree as the header shows it, and its text: the state `filter` of `TreeView`, a SQL
// condition. The header edits the parts of the condition that `write` gives. `read` finds them again in a text,
// and keeps any other part, such as one that a script wrote, as its SQL.
//
//     run, -old     contains(lower(concat_ws(' ', label, _kind)), 'run') AND NOT contains(…, 'old')
//     (check ✓)     id IN (SELECT id FROM tags WHERE tag = 'check')
//     (wafer: w1 ✕) contains(lower(CAST("wafer" AS VARCHAR)), 'w1') IS NOT TRUE
//     (2 ≤ pulse ≤ 5 ✓)   ("pulse" >= 2 AND "pulse" <= 5)

// A condition on the metadata key `key`, or any SQL condition, `sql`. `show` is "only" for the items that
// match it, "hide" for the others, and "show" while it is turned off, which the text leaves out.
export type Condition = { key: string; text: string; from: string; to: string; show: string; sql?: string }
export type Filter = { words: string; tags: Record<string, string>; conditions: Condition[] }
// A metadata key of the workspace: whether its values have a range, and whether they are numbers.
export type Key = { key: string; range: boolean; number: boolean }

const quote = (text: string) => `'${text.replaceAll("'", "''")}'`
const unquote = (sql: string) => sql.slice(1, -1).replaceAll("''", "'")
const name = (key: string) => `"${key.replaceAll('"', '""')}"`
const NUMBER = /^-?\d+(\.\d+)?(e[+-]?\d+)?$/i
const TEXT = "'(?:[^']|'')*'"
const NAME = '"(?:[^"]|"")*"'

const WORDS = "contains(lower(concat_ws(' ', label, _kind)), "
const bound = (text: string, number: boolean) =>
  number && NUMBER.test(text) ? text : `TRY_CAST(${quote(text)} AS ${number ? 'DOUBLE' : 'TIMESTAMP'})`

const conditionSql = (c: Condition, keys: Key[]): string => {
  if (c.sql !== undefined) return c.show === 'hide' ? `(${c.sql}) IS NOT TRUE` : c.sql
  const column = name(c.key)
  const number = keys.find(k => k.key === c.key)?.number ?? false
  const parts = [
    ...(c.text ? [`contains(lower(CAST(${column} AS VARCHAR)), ${quote(c.text.toLowerCase())})`] : []),
    ...(c.from.trim() ? [`${column} >= ${bound(c.from.trim(), number)}`] : []),
    ...(c.to.trim() ? [`${column} <= ${bound(c.to.trim(), number)}`] : []),
  ]
  if (!parts.length) parts.push(`${column} IS NOT NULL`)
  const sql = parts.length === 1 ? parts[0] : `(${parts.join(' AND ')})`
  return c.show === 'hide' ? `(${sql}) IS NOT TRUE` : sql
}

// The text of `filter`. An item needs one of the words, and none of those that start with `-`.
export const write = (filter: Filter, keys: Key[]): string => {
  const words = filter.words.split(',').map(word => word.trim().toLowerCase()).filter(word => word && word !== '-')
  const wanted = words.filter(word => !word.startsWith('-')).map(word => `${WORDS}${quote(word)})`)
  const parts = [
    ...(wanted.length > 1 ? [`(${wanted.join(' OR ')})`] : wanted),
    ...words.filter(word => word.startsWith('-')).map(word => `NOT ${WORDS}${quote(word.slice(1).trim())})`),
    ...Object.entries(filter.tags).map(([tag, show]) => `${show === 'hide' ? 'NOT ' : ''}id IN (SELECT id FROM tags WHERE tag = ${quote(tag)})`),
    ...filter.conditions.filter(c => c.show !== 'show').map(c => conditionSql(c, keys)),
  ]
  // An OR outside parentheses would take in the parts beside it.
  return parts.length > 1 ? parts.map(part => (split(part, 'OR').length > 1 || split(part, 'AND').length > 1 ? `(${part})` : part)).join(' AND ') : parts.join('')
}

// The parts of `sql` between each `word` that is outside quotes and parentheses.
const split = (sql: string, word: string): string[] => {
  const parts: string[] = []
  let depth = 0
  let start = 0
  for (let i = 0; i < sql.length; i++) {
    const c = sql[i]
    if (c === "'" || c === '"') {
      const end = sql.indexOf(c, i + 1)
      i = end < 0 ? sql.length : end
    } else if (c === '(') depth++
    else if (c === ')') depth--
    else if (!depth && /\s/.test(c) && new RegExp(`^${word}[\\s(]`, 'i').test(sql.slice(i + 1, i + word.length + 2))) {
      // The AND of a BETWEEN joins its two limits.
      if (word === 'AND' && /\bbetween\b(?!.*\band\b)/is.test(sql.slice(start, i))) continue
      parts.push(sql.slice(start, i).trim())
      start = i + 1 + word.length
      i = start - 1
    }
  }
  return [...parts, sql.slice(start).trim()].filter(part => part)
}

const escaped = (text: string) => text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
const WORD = new RegExp(`^${escaped(WORDS)}(${TEXT})\\)$`)
const TAG = new RegExp(`^(NOT )?id IN \\(SELECT id FROM tags WHERE tag = (${TEXT})\\)$`)
const HIDES = /^\((.*)\) IS NOT TRUE$/s
const HOLDS = new RegExp(`^contains\\(lower\\(CAST\\((${NAME}) AS VARCHAR\\)\\), (${TEXT})\\)$`)
const BOUND = new RegExp(`^(${NAME}) (>=|<=) (?:(-?[\\d.]+(?:e[+-]?\\d+)?)|TRY_CAST\\((${TEXT}) AS \\w+\\))$`, 'i')
const PRESENT = new RegExp(`^(${NAME}) IS NOT NULL$`)
// Whether the parenthesis that opens `sql` closes at its end.
const enclosed = (sql: string) => {
  if (!sql.startsWith('(') || !sql.endsWith(')')) return false
  let depth = 0
  for (let i = 0; i < sql.length; i++) {
    const c = sql[i]
    if (c === "'" || c === '"') i = Math.max(i, sql.indexOf(c, i + 1))
    else if (c === '(') depth++
    else if (c === ')' && --depth === 0) return i === sql.length - 1
  }
  return false
}

// The condition on a metadata key that `sql` is, or `undefined`.
const condition = (sql: string): Condition | undefined => {
  const found = { key: '', text: '', from: '', to: '', show: 'only' }
  for (const part of split(enclosed(sql) ? sql.slice(1, -1) : sql, 'AND')) {
    const [holds, limit, present] = [HOLDS.exec(part), BOUND.exec(part), PRESENT.exec(part)]
    const column = (holds ?? limit ?? present)?.[1]
    if (!column) return undefined
    const key = column.slice(1, -1).replaceAll('""', '"')
    if (found.key && found.key !== key) return undefined
    found.key = key
    if (holds) found.text = unquote(holds[2])
    if (limit) found[limit[2] === '>=' ? 'from' : 'to'] = limit[3] ?? unquote(limit[4])
  }
  return found.key ? found : undefined
}

// The filter that the header shows for the text `sql`.
export const read = (sql: string): Filter => {
  const filter: Filter = { words: '', tags: {}, conditions: [] }
  const words: string[] = []
  const add = (part: string) => {
    const choices = split(enclosed(part) ? part.slice(1, -1) : part, 'OR').map(choice => WORD.exec(choice))
    const not = part.startsWith('NOT ') ? WORD.exec(part.slice(4)) : null
    const tag = TAG.exec(part)
    const hides = HIDES.exec(part)
    if (!words.some(word => !word.startsWith('-')) && choices.every(choice => choice)) words.unshift(...choices.map(choice => unquote(choice![1])))
    else if (not) words.push(`-${unquote(not[1])}`)
    else if (tag) filter.tags[unquote(tag[2])] = tag[1] ? 'hide' : 'only'
    else if (hides && enclosed(`(${hides[1]})`)) {
      const inner = condition(hides[1]) ?? { key: '', text: '', from: '', to: '', sql: hides[1], show: '' }
      filter.conditions.push({ ...inner, show: 'hide' })
    } else filter.conditions.push(condition(part) ?? { key: '', text: '', from: '', to: '', show: 'only', sql: enclosed(part) ? part.slice(1, -1) : part })
  }
  split(sql, 'AND').forEach(add)
  filter.words = words.join(', ')
  return filter
}
