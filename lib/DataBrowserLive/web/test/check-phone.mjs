// Checks the web client on a phone: starts `features.jl`, opens the web client in Chromium with the screen and the
// touches of an iPhone, and moves between its screens, rearranges them and selects items. Run with
// `node test/check-phone.mjs`.

import { strict as assert } from 'node:assert'
import { devices } from 'playwright'
import { openApp, run } from './app.mjs'

const app = await openApp('features.jl', devices['iPhone 15'])
const { page, value, until } = app

const tabs = page.locator('footer .tabs button')
// The label of the tab whose screen shows, once it has stopped moving.
const shown = async () => {
  const place = await page.locator('db-window.focused').evaluate(window => window.getBoundingClientRect().left)
  return Math.abs(place) < 1 ? page.locator('footer .tabs [aria-current]').textContent() : ''
}
const shows = label => until(shown, now => now === label, `the screen ${label} does not show`)
const open = async label => {
  await tabs.filter({ hasText: label }).tap()
  await shows(label)
}
// Tap `choice` in the menu of the window on screen.
const menu = async choice => {
  await page.locator('db-window.focused > header').getByTitle('Menu').last().tap()
  await page.locator('db-picker li', { hasText: choice }).tap()
}
// The number of windows on each screen, from the left. A plot gets its label only once it is drawn.
const screens = expected => until(async () => (await tabs.allTextContents()).map(text => text.split(' + ').length), now => String(now) === String(expected), 'the screens are not those of the layout')

await run(app, {
  'each view has a screen, and a tab moves to it': async () => {
    await screens([1, 1, 1, 1])
    await open('Data')
    await open('Tree')
  },
  'a swipe moves to the next screen': async () => {
    const browser = await page.context().newCDPSession(page)
    const touch = (type, x) => browser.send('Input.dispatchTouchEvent', { type, touchPoints: x === undefined ? [] : [{ x, y: 500 }] })
    await touch('touchStart', 340)
    for (let x = 320; x > 60; x -= 20) {
      await touch('touchMove', x)
      await page.waitForTimeout(16)
    }
    await touch('touchEnd')
    await shows('Items')
  },
  'two views share a screen, and the arrangement comes back': async () => {
    await open('Data')
    await menu('Put on the screen beside it')
    await screens([1, 1, 2])
    await page.reload()
    await screens([1, 1, 2])
    await page.locator('footer .tabs button', { hasText: 'Data' }).tap()
    await menu('Give a screen of its own')
    await screens([1, 1, 1, 1])
  },
  'the first column stays while the others scroll': async () => {
    await open('Items')
    const place = name => page.locator(`.table [data-column="${name}"]`).evaluate(column => column.getBoundingClientRect().left)
    const before = await place('groups')
    await page.locator('db-window.focused .table').evaluate(table => table.scrollBy(40, 0))
    await until(() => place('groups'), now => now < before, 'the table did not scroll')
    assert.equal(await place('label'), 0)
    await page.locator('db-window.focused .table').evaluate(table => table.scrollTo(0, 0))
  },
  'a finger makes a column wider': async () => {
    await open('Items')
    const column = page.locator('.table [data-column="label"]')
    // Each change of a width replaces the elements of the columns, so one that Playwright just found can be gone.
    const width = async () => (await column.boundingBox())?.width
    const { x, y } = await column.locator('.grip').boundingBox()
    const before = await until(width, now => now, 'the table shows no columns')
    const browser = await page.context().newCDPSession(page)
    const touch = (type, x) => browser.send('Input.dispatchTouchEvent', { type, touchPoints: x === undefined ? [] : [{ x, y: y + 20 }] })
    await touch('touchStart', x + 12)
    for (let moved = 10; moved <= 60; moved += 10) await touch('touchMove', x + 12 + moved)
    await touch('touchEnd')
    await until(width, now => now === before + 60, 'the column did not get wider')
    await page.reload()
    await open('Items')
    await until(width, now => now === before + 60, 'a reload lost the width')
    await shows('Items')
  },
  'taps select several items': async () => {
    await open('Tree')
    const item = label => page.locator('.tree-line', { hasText: new RegExp(`^${label}$`) })
    const selected = () => value('views/tree/output/selection').then(ids => ids?.map?.(id => String(id.values ?? id)) ?? [...(ids ?? [])].map(String))
    await item('run 3').tap()
    await page.getByTitle('Select several').first().tap()
    await item('run 4').tap()
    await until(selected, ids => ids.length === 2, 'the taps did not select two items')
    await page.getByTitle('Select several').first().tap()
    await item('run 1').tap()
    await until(selected, ids => ids.length === 1, 'the tap did not select one item')
  },
})
