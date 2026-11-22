// Checks the shell and the table renderer in headless Chromium, against the mock host.

import { chromium } from 'playwright'
import { createServer } from 'vite'
import { strict as assert } from 'node:assert'
import { fileURLToPath } from 'node:url'
import { startHost, ROWS, SELECTION, SCROLL_TOP } from './mock-host.mjs'

let host = await startHost()
const vite = await createServer({ root: fileURLToPath(new URL('..', import.meta.url)), logLevel: 'error', server: { port: 0, strictPort: false } })
await vite.listen()
const browser = await chromium.launch({ headless: true })
try {
  const page = await browser.newPage({ viewport: { width: 1000, height: 600 } })
  const errors = []
  page.on('pageerror', error => errors.push(String(error)))
  // Chromium itself logs each failed connection while the host is away.
  page.on('console', message => {
    if (message.type() === 'error' && !message.text().includes('WebSocket connection')) errors.push(message.text())
  })
  const wrote = async (address, value) => {
    const sent = () => host.received.some(m => m.op === 'write' && m.address === address && JSON.stringify(m.value) === JSON.stringify(value))
    for (let i = 0; i < 100 && !sent(); i++) await page.waitForTimeout(20)
    assert(sent(), `no write of ${JSON.stringify(value)} to ${address}`)
  }
  await page.goto(`${vite.resolvedUrls.local[0]}?host=ws://127.0.0.1:${host.port}/runtime`)

  // Without a layout in the workspace, a window appears for each view; the kind without a renderer shows its name.
  const windows = page.locator('db-window:visible')
  const t1 = page.locator('db-window[data-id="w-t1"]')
  const focused = () => page.locator('db-window.focused').getAttribute('data-id')
  const width = async () => (await t1.boundingBox()).width
  await windows.nth(2).waitFor()
  assert.equal(await windows.count(), 3)
  assert.equal(await windows.nth(2).locator('div').innerText(), 'map')

  // Rows paint, from the first one.
  await t1.locator('.row[data-row="0"]').waitFor()
  assert.match(await t1.locator('.row[data-row="0"]').innerText(), /item 0/)

  // An empty list and a missing value show as empty cells, a list shows its elements, and a number
  // has few digits, with every digit in its tooltip. The id has no column.
  const t2 = page.locator('db-window[data-id="w-t2"]')
  const cells = row => t2.locator(`.row[data-row="${row}"] > div`).allTextContents()
  await t2.locator('.row[data-row="2"]').waitFor()
  assert.deepEqual((await cells(0)).slice(0, 5), ['S1', '/data/cryostat/2026/cooldown-0/run/measurement-0.csv', 'good, checked', '4', '12'])
  assert.deepEqual((await cells(1)).slice(0, 5), ['S2', '/data/cryostat/2026/cooldown-1/run/measurement-1.csv', '', '6', ''])
  assert.equal(await t2.locator('.row[data-row="2"] > div', { hasText: '13.7632' }).getAttribute('title'), String(12 + 8 * Math.sin(2 / 9)))

  // A wide table asks the host for the columns on screen alone, and scrolls sideways under a
  // header that stays at the top. A column of several types shows each cell by its type.
  const asked = name => host.received.some(m => m.op === 'scan' && m.address === 'view/t2/input/rows' && m.columns?.includes(name))
  assert(!asked('mixed'))
  await t2.locator('.table').evaluate(el => el.scrollTo(10_000, 240))
  await t2.locator('.header > div', { hasText: 'mixed' }).waitFor()
  await t2.locator('.row[data-row="11"]').waitFor()
  assert(asked('mixed'))
  assert.deepEqual([(await cells(10)).at(-1), (await cells(11)).at(-1)], ['1.25', 'text'])
  assert.equal(await t2.locator('.table').evaluate(el => el.querySelector('.header').getBoundingClientRect().top - el.getBoundingClientRect().top), 0)
  await t2.locator('.table').evaluate(el => el.scrollTo(0, 0))
  await t2.locator('.row[data-row="0"]').waitFor()

  // Dragging the right border of a header changes the width of its column, and dragging a header
  // moves its column; the picker of columns hides one. Each change goes to the state of the view.
  const names = expected =>
    page.waitForFunction(
      expected => [...document.querySelectorAll('db-window[data-id="w-t2"] .header > div')].map(div => div.textContent).join().startsWith(expected),
      expected,
    )
  // A redraw replaces the headers, so the place of one is read in one step.
  const name = text =>
    page.evaluate(text => {
      const box = [...document.querySelectorAll('db-window[data-id="w-t2"] .header > div')].find(div => div.textContent === text)?.getBoundingClientRect()
      return box && { x: box.x, width: box.width }
    }, text)
  const drag = async (from, to) => {
    await page.mouse.move(from, 36)
    await page.mouse.down()
    await page.mouse.move(to, 36, { steps: 3 })
    await page.mouse.up()
  }
  const sample = await name('sample')
  await drag(sample.x + sample.width - 2, sample.x + sample.width + 58)
  await wrote('view/t2/state/widths', { sample: 200 })
  await page.waitForFunction(() => document.querySelector('db-window[data-id="w-t2"] .header > div').offsetWidth === 200)
  const tags = await name('tags')
  await drag(tags.x + 20, sample.x + 20)
  await wrote('view/t2/state/order', ['tags', 'sample', 'file', 'temperature', 'resistance', 'mixed'])
  await names('tags,sample,file')
  await page.keyboard.press('Alt+KeyC')
  await page.keyboard.type('temp')
  await page.keyboard.press('Enter')
  await wrote('view/t2/state/hidden', ['id', 'temperature'])
  await page.waitForFunction(() => ![...document.querySelectorAll('db-window[data-id="w-t2"] .header > div')].some(div => div.textContent === 'temperature'))

  // A click on a header sorts the rows in the host, a second click reverses the order, and a third removes the sort.
  const header = () => page.locator('db-window[data-id="w-t2"] .header > div', { hasText: 'sample' })
  const second = text => page.locator('db-window[data-id="w-t2"] .row[data-row="1"] > div', { hasText: text }).first().waitFor()
  await header().click({ position: { x: 20, y: 12 } })
  await second('S1')
  assert.equal(await header().getAttribute('aria-sort'), 'ascending')
  await header().click({ position: { x: 20, y: 12 } })
  await second('S7')
  await header().click({ position: { x: 20, y: 12 } })
  await second('S2')
  await wrote('view/t2/state/sortBy', '')

  // A click selects a row, Cmd or Ctrl adds one, Shift selects a range, and the Down key moves the
  // selection. A selection written elsewhere shows in the table.
  const row = number => page.locator(`db-window[data-id="w-t2"] .row[data-row="${number}"]`)
  const selection = ids =>
    page.waitForFunction(
      ids => [...document.querySelectorAll('db-window[data-id="w-t2"] .row.selected')].map(row => row.dataset.id).join() === ids,
      ids,
    )
  await row(2).click()
  await row(4).click({ modifiers: ['ControlOrMeta'] })
  await wrote('view/t2/output/selection', ['m-2', 'm-4'])
  await selection('m-2,m-4')
  await row(6).click({ modifiers: ['Shift'] })
  await wrote('view/t2/output/selection', ['m-4', 'm-5', 'm-6'])
  await page.keyboard.press('ArrowDown')
  await wrote('view/t2/output/selection', ['m-7'])
  host.write('view/t2/output/selection', ['m-1', 'm-3'])
  await selection('m-1,m-3')

  // Scrolling shows later rows, and the position goes to the view's state.
  await t1.locator('.table').evaluate(el => (el.scrollTop = 50_000 * 24))
  await t1.locator('.row[data-row="50000"]').waitFor()
  assert.match(await t1.locator('.row[data-row="50000"]').innerText(), /item 50000/)
  await wrote(SCROLL_TOP, 50_000 * 24)

  // Only visible rows were scanned.
  const scans = host.received.filter(m => m.op === 'scan' && m.address === ROWS)
  assert(scans.length > 0 && scans.length < 10)
  assert(scans.every(m => m.rows[1] - m.rows[0] < 50))

  // A click writes the selection.
  await t1.locator('.row[data-row="50003"]').click()
  await wrote(SELECTION, ['item-50003'])

  // A new revision from the host redraws.
  host.publish(ROWS)
  await t1.locator('.row[data-row="50000"]', { hasText: /item 50000\s*2$/ }).waitFor()

  // Alt with an arrow key moves the focus to the window on that side.
  await page.keyboard.press('Alt+ArrowRight')
  assert.equal(await focused(), 'w-t2')
  assert(await page.locator('db-window[data-id="w-t2"]').evaluate(el => el === document.activeElement))

  // A split adds a window of the same view and focuses it; closing it leaves the other windows.
  await page.keyboard.press('Alt+KeyV')
  assert.equal(await windows.count(), 4)
  assert.equal(await page.locator('db-window.focused .view').innerText(), 't2')
  await page.keyboard.press('Alt+KeyQ')
  assert.equal(await windows.count(), 3)
  assert.equal(await focused(), 'w-t2')

  // The picker of views opens another view in the focused window, which leaves t2 with no window.
  await page.keyboard.press('Alt+KeyO')
  await page.keyboard.type('m1')
  await page.keyboard.press('Enter')
  assert.equal(await page.locator('db-window.focused .view').innerText(), 'm1')
  assert.match(await page.locator('footer').innerText(), /1 with no window/)

  // The border between the two halves moves with the keyboard and with the mouse.
  const before = await width()
  await page.keyboard.press('Control+Alt+ArrowLeft')
  assert.equal(await width(), before - 50)
  await page.mouse.move(await width(), 300)
  await page.mouse.down()
  await page.mouse.move(300, 300, { steps: 3 })
  await page.mouse.up()
  assert.equal(await width(), 299)

  // The command palette filters as the user types, and runs a command with Enter.
  await page.keyboard.press('Alt+KeyP')
  await page.keyboard.type('zoom')
  await page.keyboard.press('Enter')
  assert.equal(await windows.count(), 1)

  // The layout went to the workspace: a client that starts again shows the same arrangement,
  // and the table opens at the scroll position kept in the view's state.
  await wrote('layout', await page.evaluate(() => document.querySelector('db-tiling').layout))
  await page.reload()
  await t1.locator('.row[data-row="50000"]').waitFor()
  assert.equal(await width(), 299)
  assert.equal(await page.locator('db-window.focused .view').innerText(), 't1')
  assert.equal(await page.locator('db-window .view', { hasText: 'm1' }).count(), 2)

  // When the host restarts, the client connects again and redraws: the new host is at revision 1.
  const port = host.port
  await host.close()
  host = await startHost(port)
  await page.locator('.row', { hasText: /item \d+\s*1$/ }).first().waitFor()

  assert.deepEqual(errors, [])
  console.log('ok')
} finally {
  await browser.close()
  await vite.close()
  await host.close()
}
