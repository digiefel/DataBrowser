// Checks the panel that connects a phone: starts `features.jl`, whose Tailscale is made up, opens the panel from the
// command palette and as an agent does, and allows and refuses the connection. Run with
// `node test/check-connect.mjs`.

import { strict as assert } from 'node:assert'
import { openApp, run } from './app.mjs'

const app = await openApp('features.jl')
const { page, until, value } = app
const panel = page.locator('db-picker .connect')
const step = async () => JSON.parse(await value('phone')).step
const click = text => panel.getByRole('button', { name: text, exact: true }).click()
const ask = async () => (await fetch(`${(await page.evaluate(() => window.databrowser)).replace(/^ws/, 'http')}/phone?wait=30`, { method: 'POST' })).status

await run(app, {
  'the user allows a phone, and gets its code': async () => {
    await page.keyboard.press('Alt+p')
    await page.locator('db-picker input').fill('Connect a phone')
    await page.keyboard.press('Enter')
    await panel.getByText('ada@example.com').waitFor()
    await page.keyboard.press('Enter')
    assert.equal(await step(), 'permission')
    await click('Allow')
    await panel.locator('.code svg').waitFor()
    await click('Disconnect')
    await panel.getByText('can then open this workspace').waitFor()
    await click('Cancel')
    await panel.waitFor({ state: 'detached' })
  },
  'an agent asks, and the user refuses': async () => {
    const answer = ask()
    await panel.getByText('An agent asks').waitFor()
    await click("Don't allow")
    assert.equal(await answer, 403)
    assert.equal(await step(), 'permission')
  },
  'an agent asks, and the user allows': async () => {
    const answer = ask()
    await panel.getByText('An agent asks').waitFor()
    await click('Allow')
    assert.equal(await answer, 200)
    await panel.locator('.code svg').waitFor()
    await until(step, now => now === 'connected', 'the phone is not connected')
  },
})
