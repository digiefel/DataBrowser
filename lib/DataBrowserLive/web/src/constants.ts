// How a control writes a value into the code: in the form that the code has. `1.5e-9` stays in this notation, and `RGBf(1, 0, 0)`
// stays a call. The controls are in controls.ts.

// How a number is written: the digits after the point, what follows them, such as `e-9` or `f0`, and whether `_` separates thousands.
type Written = { digits: number; power: string; whole: boolean; grouped: boolean }
export function written(text: string): Written {
  const [, digits = '', power = ''] = text.match(/^-?[\d_]*(?:\.(\d*))?([ef][+-]?\d+)?$/) ?? []
  return { digits: digits.length, power, whole: !text.includes('.') && !power, grouped: text.includes('_') }
}
export const valueOf = (text: string) => Number(text.replaceAll('_', '').replace('f', 'e'))
/** Write `value` as `form` says, with more digits after the point if `step` needs them. */
export function write(value: number, form: Written, step: number): string {
  const scale = form.power ? Number(`1e${form.power.slice(1)}`) : 1
  const needed = Math.max(0, -Math.floor(Math.log10(step / scale) + 1e-9))
  if (form.whole && !needed) {
    const digits = String(Math.round(value))
    return form.grouped ? digits.replace(/\B(?=(\d{3})+$)/g, '_') : digits
  }
  let text = (value / scale).toFixed(Math.min(12, Math.max(needed, form.digits)))
  // `0.50` needs no last zero, unless the user wrote it.
  while (text.includes('.') && text.endsWith('0') && text.length - text.indexOf('.') - 1 > Math.max(1, form.digits)) text = text.slice(0, -1)
  return (text.includes('.') || form.power ? text : `${text}.0`) + form.power
}
/**
 * The ends and the step of a slider for `value`. The code says nothing about the values that make sense, so the slider goes
 * from 0 to twice the value, and the opacity from 0 to 1. When the user lets go at an end, the slider gets new ends.
 */
export function slider(value: number, whole: boolean, name: string): { low: number; high: number; step: number } {
  const reach = Math.abs(value) || (whole ? 5 : 0.5)
  let [low, high] = value > 0 ? [0, 2 * reach] : value < 0 ? [-2 * reach, 0] : [-reach, reach]
  if (whole && value > 0) high = Math.max(10, high)
  if (whole && value < 0) low = Math.min(-10, low)
  if (/alpha|opacity/i.test(name) && value >= 0 && value <= 1) [low, high] = [0, 1]
  const step = 10 ** Math.floor(Math.log10((high - low) / 100) + 1e-9)
  return { low, high, step: whole ? Math.max(1, step) : step }
}

/** The color whose red, green and blue, each from 0 to 1, are `parts`, such as `#dc143c`. */
export const hexOf = (parts: number[]) => '#' + parts.map(part => Math.round(part * 255).toString(16).padStart(2, '0')).join('')
const short = (value: number, digits: number) => String(Number(value.toFixed(digits)))

/** Write a color in the form of `text`. `name` is the text of a color with a name, such as `:crimson`. */
export function writeColor(text: string, parts: number[], opacity: number, name = ''): string {
  const call = text.match(/^(RGBA?f?)\(/)?.[1]
  const clear = opacity < 0.995
  if (call) return `${clear && !call.includes('A') ? call.replace('RGB', 'RGBA') : call}(${[...parts, ...(clear || call.includes('A') ? [opacity] : [])].map(part => short(part, 3)).join(', ')})`
  if (text.startsWith('colorant')) return `colorant"${hexOf(clear ? [...parts, opacity] : parts)}"`
  const plain = name || `"${hexOf(parts)}"`
  return clear ? `(${plain}, ${short(opacity, 2)})` : plain
}

/** Write the date `time`, in milliseconds since 1970, in the form of `text`, such as `DateTime(2026, 12, 20)` or `Date("2026-12-20")`. */
export function writeDate(text: string, time: number): string {
  const [, start, type, given] = text.match(/^((?:Dates\.)?(DateTime|Date|Time)\()([^]*)\)$/)!
  const iso = new Date(time).toISOString().slice(0, 23)
  if (given.trim().startsWith('"')) return `${start}"${type === 'Date' ? iso.slice(0, 10) : (type === 'Time' ? iso.slice(11) : iso).replace(/\.000$/, '')}")`
  const parts = iso.split(/[-T:.]/).map(Number)
  const wanted = type === 'Date' ? parts.slice(0, 3) : type === 'Time' ? parts.slice(3) : parts
  // The parts at the end that are 0 stay away, unless the code has them.
  const least = Math.max(type === 'Time' ? 2 : 3, given.split(',').length)
  while (wanted.length > least && !wanted.at(-1)) wanted.pop()
  return `${start}${wanted.join(', ')})`
}

/** Write `value` as a text in Julia, where `$` starts a value inside the text. */
export const writeText = (value: string) => `"${value.replace(/[\\"$]/g, '\\$&')}"`
