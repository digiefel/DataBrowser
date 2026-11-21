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

  // A window appears for each view; the kind without a renderer shows its name.
  await page.locator('db-window').nth(1).waitFor()
  assert.equal(await page.locator('db-window').count(), 2)
  assert.equal(await page.locator('db-window').nth(1).locator('div').innerText(), 'plot')

  // Rows paint, from the first one.
  await page.locator('.row[data-row="0"]').waitFor()
  assert.match(await page.locator('.row[data-row="0"]').innerText(), /item 0/)

  // Scrolling shows later rows, and the position goes to the view's state.
  await page.locator('.table').evaluate(el => (el.scrollTop = 50_000 * 24))
  await page.locator('.row[data-row="50000"]').waitFor()
  assert.match(await page.locator('.row[data-row="50000"]').innerText(), /item 50000/)
  await wrote(SCROLL_TOP, 50_000 * 24)

  // Only visible rows were scanned.
  const scans = host.received.filter(m => m.op === 'scan' && m.address === ROWS)
  assert(scans.length > 0 && scans.length < 10)
  assert(scans.every(m => m.rows[1] - m.rows[0] < 50))

  // A click writes the selection.
  await page.locator('.row[data-row="50003"]').click()
  await wrote(SELECTION, ['item-50003'])

  // A new revision from the host redraws.
  host.publish(ROWS)
  await page.locator('.row[data-row="50000"]', { hasText: /item 50000\s*2$/ }).waitFor()

  // Alt with an arrow key moves the keyboard focus to the other window.
  await page.keyboard.press('Alt+ArrowDown')
  assert(await page.locator('db-window').nth(1).evaluate(el => el === document.activeElement))

  // A client that starts again opens at the scroll position kept in the view's state.
  await page.reload()
  await page.locator('.row[data-row="50000"]').waitFor()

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
