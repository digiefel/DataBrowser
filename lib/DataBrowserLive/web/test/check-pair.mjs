// Checks the button "Pair device" and its panel: starts `features.jl`, whose Tailscale is made up, and pairs and unpairs
// from the button and from the command palette. Run with `node test/check-pair.mjs`.

import { strict as assert } from 'node:assert'
import { openApp, run } from './app.mjs'

const app = await openApp('features.jl')
const { page, until, value } = app
const panel = page.locator('db-picker .pair')
const step = async () => JSON.parse(await value('pairing')).step
const click = text => panel.getByRole('button', { name: text, exact: true }).click()

await run(app, {
  'a click on the button shows the code': async () => {
    await page.locator('[data-command="device.pair"]').click()
    await panel.locator('.code svg').waitFor()
    assert.equal(await step(), 'paired')
    await click('Done')
    await panel.waitFor({ state: 'detached' })
    await page.locator('[data-command="device.pair"].on').waitFor()
  },
  'the command shows the code again, and unpairs': async () => {
    await page.keyboard.press('Alt+p')
    await page.locator('db-picker input').fill('Pair device')
    await page.keyboard.press('Enter')
    await panel.locator('.code svg').waitFor()
    await click('Unpair')
    await panel.waitFor({ state: 'detached' })
    await until(step, now => now === 'ready', 'the workspace is still paired')
  },
})
