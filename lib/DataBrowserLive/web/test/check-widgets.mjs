// Checks how the widgets of DataBrowserWidgets write a value into the code: in the form that the code had. It needs no browser and no Julia.
// Run with `npm test`.

import assert from 'node:assert/strict'

// The file adds its styles to the document once it loads.
globalThis.document = { createElement: () => ({}), getElementById: () => null, head: { append() {} } }
const { slider, valueOf, write, writeColor, writeDate, written } = await import('../../../DataBrowserWidgets/web/widgets.js')

const number = (text, value, step) => write(value, written(text), step)
assert.equal(number('9', 11.2, 1), '11')
assert.equal(number('0.5', 0.62, 0.01), '0.62')
assert.equal(number('0.50', 0.6, 0.1), '0.60')
assert.equal(number('3.0', 4, 1), '4.0')
assert.equal(number('1.5e-9', 2.1e-9, 1e-10), '2.1e-9')
assert.equal(number('1f0', 2, 1), '2f0')
assert.equal(number('1_000_000', 1250000, 10000), '1_250_000')
assert.equal(valueOf('-1_000.5'), -1000.5)
assert.equal(valueOf('2f-1'), 0.2)

// A slider holds the value in its middle, and has about 100 steps or whole ones.
assert.deepEqual(slider(9, true, 'width'), { low: 0, high: 18, step: 1 })
assert.deepEqual(slider(-3, false, ''), { low: -6, high: 0, step: 0.01 })
assert.deepEqual([slider(0, false, '').low, slider(0, false, '').high], [-0.5, 0.5])
assert.equal(slider(0.8, false, 'alpha').high, 1)

const red = [1, 0, 0]
assert.equal(writeColor(':blue', red, 1, ':red'), ':red')
assert.equal(writeColor(':blue', red, 1), '"#ff0000"')
assert.equal(writeColor('(:blue, 0.3)', red, 0.5, ':red'), '(:red, 0.5)')
assert.equal(writeColor('RGBf(0, 0, 1)', red, 1), 'RGBf(1, 0, 0)')
assert.equal(writeColor('RGBf(0, 0, 1)', red, 0.25), 'RGBAf(1, 0, 0, 0.25)')
assert.equal(writeColor('Makie.RGBf(0, 0, 1)', red, 1), 'Makie.RGBf(1, 0, 0)')
assert.equal(writeColor('MyApp.BGRf(0, 0, 1)', red, 0.25), 'MyApp.BGRAf(1, 0, 0, 0.25)')
assert.equal(writeColor('colorant"blue"', red, 1, ':red'), 'colorant"#ff0000"')

const time = Date.UTC(2027, 0, 5, 14, 30)
assert.equal(writeDate('Date(2026, 12, 20)', time), 'Date(2027, 1, 5)')
assert.equal(writeDate('Dates.DateTime(2026, 12, 20)', time), 'Dates.DateTime(2027, 1, 5, 14, 30)')
assert.equal(writeDate('D.Date(2026, 12, 20)', time), 'D.Date(2027, 1, 5)')
assert.equal(writeDate('DateTime("2026-12-20T00:00:00")', time), 'DateTime("2027-01-05T14:30:00")')
assert.equal(writeDate('Time(8, 0, 0)', time), 'Time(14, 30, 0)')

console.log('The widgets write each value as the code had it.')
