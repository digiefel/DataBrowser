// Checks what a user does in the tree, in the metadata table and in the status window, with the mouse
// and the keyboard, against the Julia host `features.jl`. Run with `npm test`, or alone, with a part
// of the name of a step to run only the steps that hold it.

import { strict as assert } from 'node:assert'
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { openApp, run } from './app.mjs'

const app = await openApp('features.jl')
const { page, ws, window, focus, until, choose, value } = app
const press = key => page.keyboard.press(key)
const tree = window('w-tree')
const table = window('w-table')

const RUNS = ['run 1', 'run 10', 'run 2', 'run 3', 'run 4']
const texts = (within, selector) => () => within.locator(selector).allTextContents()
const labels = texts(tree, '.tree-line .tree-label')
const selected = texts(tree, '.tree-line.selected .tree-label')
const equal = expected => found => JSON.stringify(found) === JSON.stringify(expected)
const shows = (read, expected, what) => until(read, equal(expected), what)
const line = text => tree.locator('.tree-line', { has: page.getByText(text, { exact: true }) })
const chip = text => tree.locator('.toolbar .chip', { hasText: text })
// The items besides the group `files`, which shows only while no filter is on.
const singles = ['bytes', 'image', 'number', 'page', ...RUNS, 'settings', 'text']
const all = ['bytes', 'files', 'image', 'number', 'page', ...RUNS, 'settings', 'text']
const column = name => table.locator(`.header [data-column="${name}"]`)
const cells = async name => {
  const at = await table.locator('.header [data-column]').evaluateAll((columns, name) => columns.findIndex(column => column.dataset.column === name), name)
  return table.locator('.rows .row').evaluateAll((rows, at) => rows.map(row => row.children[at]?.textContent), at)
}

await shows(labels, all, 'the tree does not show every item')

// Take back the filters, the order and the groups that a failed step left.
const clean = async () => {
  for (const [name, value] of Object.entries({ search: '', filter: '', sort: 'label', groupby: {}, failed: 'hide' })) await ws.write(`views/tree/state/${name}`, value)
}

await run(app, {
  'select items with the mouse': async () => {
    await line('run 2').click()
    await shows(selected, ['run 2'])
    await line('run 4').click({ modifiers: ['ControlOrMeta'] })
    await shows(selected, ['run 2', 'run 4'])
    await line('run 2').click({ modifiers: ['ControlOrMeta'] })
    await shows(selected, ['run 4'])
    await line('run 4').click()
    await line('run 1').click({ modifiers: ['Shift'] })
    await shows(selected, RUNS, 'Shift and a click did not select the items between')
    // The table and the data show the selected items.
    await shows(() => cells('label'), RUNS, 'the table does not show the selected items')
    await shows(texts(window('w-data'), '.value-label'), RUNS, 'the data window does not show the selected items')
  },

  'select items with the keyboard': async () => {
    await line('run 1').click()
    await press('ArrowDown')
    await shows(selected, ['run 10'])
    await press('Shift+ArrowDown')
    await press('Shift+ArrowDown')
    await shows(selected, ['run 10', 'run 2', 'run 3'])
    await press('ArrowUp')
    await shows(selected, ['run 2'])
    await page.keyboard.type('set')
    await shows(selected, ['settings'], 'the letters did not select the item')
    await press('ControlOrMeta+a')
    await shows(selected, all, 'not every item is selected')
  },

  'filter by words': async () => {
    const field = tree.locator('input.field')
    await field.fill('run, -10')
    await shows(labels, ['run 1', 'run 2', 'run 3', 'run 4'])
    await line('run 1').click()
    await press('ControlOrMeta+a')
    await shows(selected, ['run 1', 'run 2', 'run 3', 'run 4'], 'the selection holds items that the filter hides')
    for (const text of ["it's", '%', '"', '(']) {
      await field.fill(text)
      await tree.getByText('No matches').waitFor()
    }
    await field.fill('')
    await shows(labels, all, 'the items did not come back')
  },

  // A narrow window keeps its controls in view, and room to type.
  'the toolbar of a narrow window': async () => {
    const LAYOUT = 'clients/DataBrowserLive/layout'
    const layout = JSON.parse(await value(LAYOUT))
    await ws.write(LAYOUT, { ...layout, ratio: 0.12 })
    const inside = async () => {
      const { x, width } = await tree.boundingBox()
      const places = await tree.locator('.toolbar :is(input, button)').evaluateAll(controls => controls.map(control => control.getBoundingClientRect().toJSON()))
      return { width, ok: places.length > 3 && places.every(place => place.left >= x && place.right <= x + width && place.width > 20), field: places[0].width / width }
    }
    await until(inside, found => found.width < 150 && found.ok && found.field > 0.6, 'the controls do not fit')
    await ws.write(LAYOUT, layout)
    await until(async () => (await tree.boundingBox()).width, width => width > 500, 'the window did not get its size back')
  },

  // A click on a tag shows the items without it, then those with it, then all.
  'filter by a tag': async () => {
    await chip('check').click()
    await shows(labels, singles.filter(label => label !== 'run 2'))
    await chip('check').click()
    await shows(labels, ['run 2'])
    await chip('check').click()
    await shows(labels, all)
  },

  'filter by metadata': async () => {
    await chip('+ Filter').click()
    await choose('pulse')
    // The new filter shows the items that have the key, and its menu asks for a range of numbers.
    await shows(labels, RUNS)
    const menu = page.locator('.tree-menu')
    await menu.getByPlaceholder('From').fill('2')
    await menu.getByPlaceholder('To').fill('4')
    await shows(labels, ['run 2', 'run 3', 'run 4'])
    await press('Escape')
    await menu.waitFor({ state: 'detached' })
    // A second filter, on a text.
    await chip('+ Filter').click()
    await choose('operator')
    await menu.getByPlaceholder('Contains').fill('ada')
    await shows(labels, ['run 3'])
    await press('Escape')
    // A click turns a filter off, and another one inverts it.
    await chip('operator').click()
    await shows(labels, ['run 2', 'run 3', 'run 4'])
    await chip('operator').click()
    await shows(labels, ['run 2', 'run 4'])
    for (const key of ['operator', 'pulse']) {
      await chip(key).click({ button: 'right' })
      await menu.getByText('Remove').click()
      await chip(key).waitFor({ state: 'detached' })
    }
    await shows(labels, all)
  },

  // The filters of a view come back when the page loads again.
  'keep the filters': async () => {
    await chip('+ Filter').click()
    await choose('pulse')
    await page.locator('.tree-menu').getByPlaceholder('From').fill('3')
    await shows(labels, ['run 10', 'run 3', 'run 4'])
    await until(() => value('views/tree/state/filter'), text => /pulse/.test(text), 'the workspace did not get the filter')
    await page.reload()
    await shows(labels, ['run 10', 'run 3', 'run 4'], 'the filter is gone after the reload')
    await chip('pulse ≥ 3').click({ button: 'right' })
    await page.locator('.tree-menu').getByText('Remove').click()
    await shows(labels, all)
  },

  'sort': async () => {
    const sort = async text => {
      await tree.getByRole('button', { name: 'Sort' }).click()
      await page.locator('.tree-menu input').fill(text)
      await press('Enter')
      await page.locator('.tree-menu').waitFor({ state: 'detached' })
    }
    await sort('pulse DESC, label')
    await until(async () => (await labels()).filter(label => RUNS.includes(label)), equal(['run 10', 'run 4', 'run 3', 'run 2', 'run 1']), 'the runs are not in the order of their pulse')
    // An order that is no SQL says so, and the tree works again with the next one.
    await sort('no_such_key')
    await until(() => tree.innerText(), text => /no_such_key.*not found|error/i.test(text.split('Filter').at(-1)), 'the tree does not say that the order is wrong')
    await sort('label')
    await shows(labels, all, 'the tree did not recover from a wrong order')
  },

  'group': async () => {
    const button = tree.getByRole('button', { name: 'Group by' })
    await button.click()
    await page.locator('.tree-menu button').first().click()
    await press('Escape')
    await shows(labels, ['files'], 'the tree does not show the group alone')
    assert.equal(await line('files').locator('.tree-count').textContent(), '11')
    // The triangle opens the group, and so does the Right key; Left closes it.
    await line('files').locator('.tree-twisty').click()
    await until(labels, found => found.length === 12, 'the group did not open')
    await line('run 3').click()
    await press('ArrowLeft')
    await shows(selected, ['files'], 'Left did not move to the group')
    await press('ArrowLeft')
    await shows(labels, ['files'], 'Left did not close the group')
    await press('ArrowRight')
    await until(labels, found => found.length === 12, 'Right did not open the group')
    // The menu of a group selects its members.
    await line('files').click({ button: 'right' })
    await page.locator('.tree-menu').getByText('Select members').click()
    await until(selected, found => found.length === 11 && !found.includes('files'), 'the members are not selected')
    await button.click()
    await page.locator('.tree-menu button').first().click()
    await press('Escape')
    await shows(labels, all)
  },

  // A click on the badge shows the failed items alone, then beside the others, then hides them.
  'failed items': async () => {
    const badge = tree.locator('.tree-badge')
    assert.match(await badge.textContent(), /failed 1/)
    await badge.click()
    await shows(labels, ['south/broken.run'])
    await badge.click()
    await until(labels, found => found.length === all.length + 1, 'the failed item is not among the others')
    await badge.click()
    await shows(labels, all)
  },

  'scroll a long tree': async () => {
    // A small window: the last item shows after the End of a scroll, and a click there selects it.
    await page.setViewportSize({ width: 1200, height: 420 })
    const main = tree.locator('.tree-main')
    await main.evaluate(element => (element.scrollTop = element.scrollHeight))
    await line('text').click()
    await shows(selected, ['text'])
    await page.setViewportSize({ width: 1200, height: 800 })
  },

  'sort the table': async () => {
    await line('run 1').click()
    await line('run 4').click({ modifiers: ['Shift'] })
    await shows(() => cells('label'), RUNS)
    await column('operator').click()
    await until(() => cells('operator'), found => equal(['Ada', 'Ada', 'Bo', 'Bo', 'Bo'])(found), 'the table is not sorted')
    assert.equal(await column('operator').getAttribute('aria-sort'), 'ascending')
    await column('operator').click()
    await until(() => cells('operator'), equal(['Bo', 'Bo', 'Bo', 'Ada', 'Ada']), 'the order of the table is not reversed')
    await column('operator').click()
    await until(() => column('operator').getAttribute('aria-sort'), order => order === null, 'the third click did not remove the order')
  },

  'select rows of the table': async () => {
    const chosen = texts(table, '.rows .row.selected > :first-child')
    const row = i => table.locator('.rows .row').nth(i)
    await row(1).click()
    await shows(chosen, ['run 10'])
    await row(3).click({ modifiers: ['Shift'] })
    await shows(chosen, ['run 10', 'run 2', 'run 3'])
    await row(2).click({ modifiers: ['ControlOrMeta'] })
    await shows(chosen, ['run 10', 'run 3'])
    await press('ArrowDown')
    await until(chosen, found => found.length === 1, 'the arrow key did not select one row')
  },

  'columns of the table': async () => {
    const names = () => table.locator('.header [data-column]').evaluateAll(columns => columns.map(column => column.dataset.column))
    const before = await names()
    // The picker hides a column, and shows it again.
    await focus('w-table')
    await press('Alt+c')
    await choose('groups')
    await shows(names, before.filter(name => name !== 'groups'))
    await table.locator('.header [data-command="metadata.columns"]').click()
    await choose('groups')
    await shows(names, before)
    // The right border of a name changes the width of its column.
    const width = name => column(name).evaluate(element => element.offsetWidth)
    // The place of a name on the page. A name that the table replaces at this moment has a width of zero.
    const placed = name => until(() => column(name).evaluate(element => element.getBoundingClientRect().toJSON()), place => place.width > 0, 'the column has no width')
    const { x, y, width: old } = await placed('label')
    const grip = [x + old - 2, y + 10]
    await page.mouse.move(...grip)
    await page.mouse.down()
    await page.mouse.move(grip[0] - 50, grip[1], { steps: 4 })
    await page.mouse.up()
    await until(() => width('label'), now => Math.abs(now - old + 50) < 3, 'the column has not the new width')
    // A name dragged onto another moves its column.
    const from = await placed('filename')
    await page.mouse.move(from.x + 30, y + 10)
    await page.mouse.down()
    await page.mouse.move(x + 5, y + 10, { steps: 5 })
    await page.mouse.up()
    await until(names, found => found[0] === 'filename', 'the column did not move')
    await page.reload()
    await until(names, found => found[0] === 'filename', 'the order of the columns is gone after the reload')
    assert.ok(Math.abs((await width('label')) - old + 50) < 3, 'the width is gone after the reload')
  },

  'status window': async () => {
    await page.locator('footer .work').click()
    const status = page.locator('db-status')
    const error = status.locator('.status-line')
    await error.waitFor()
    assert.match(await error.textContent(), /broken\.run/)
    await error.locator('.twisty').click()
    await until(() => status.locator('.status-message').textContent(), text => /no number/.test(text), 'the message of the error does not show')
    const filter = status.getByPlaceholder('Filter')
    await filter.fill('nothing like it')
    await error.waitFor({ state: 'detached' })
    await filter.fill('broken')
    await error.waitFor()
    await status.locator('.close').click()
    await status.waitFor({ state: 'detached' })
    await press('Alt+p')
    await choose('Status')
    await status.waitFor()
    await press('Escape')
    await status.waitFor({ state: 'detached' })
  },

  'settings screen': async () => {
    const setting = async name => (await value('config')).find(row => row.name === name)
    const given = await setting('cache_memory_limit')
    await press('ControlOrMeta+,')
    const screen = page.locator('db-settings')
    const line = screen.locator('.setting', { hasText: 'Cache memory limit' })
    const limit = screen.getByLabel('Cache memory limit')
    const reset = line.getByRole('button', { name: 'Reset' })
    await until(() => limit.inputValue(), text => text === JSON.parse(given.value), 'the limit of the cache does not show')
    assert.equal(await reset.isVisible(), false)
    // The workspace refuses a text that is no size, and Escape gives the setting back.
    await limit.fill('a lot')
    await press('Enter')
    await line.locator('.failed').waitFor()
    assert.equal((await setting('cache_memory_limit')).value, given.value)
    await limit.click()
    await press('Escape')
    assert.equal(await limit.inputValue(), JSON.parse(given.value))
    // A change shows "Reset", which brings back the value of the project.
    await limit.fill('2 GB')
    await press('Enter')
    await reset.click()
    await reset.waitFor({ state: 'hidden' })
    assert.equal((await setting('cache_memory_limit')).value, given.value)
    // A change from elsewhere shows too.
    await ws.write('config/store_write_item_limit', 500)
    await until(() => screen.getByLabel('Store write item limit').inputValue(), text => text === '500', 'a change of a script does not show')
    // A switch turns a module off.
    const { name } = (await value('modules'))[0]
    await screen.getByLabel(name).click()
    await until(async () => (await value('modules'))[0].on, on => !on, 'the module is still on')
    await screen.getByLabel(name).click()
    await until(async () => (await value('modules'))[0].on, on => on, 'the module is still off')
    await press('Escape')
    await screen.waitFor({ state: 'detached' })
  },

  // Files that appear, change and go show in the tree without an action of the user.
  'follow the files': async () => {
    const file = join(app.folder, 'files', 'south', 'broken.run')
    writeFileSync(file, '6')
    await until(labels, found => found.includes('run 6'), 'the repaired file has no item')
    await until(() => tree.locator('.tree-badge').textContent(), text => /failed 0/.test(text), 'the badge still counts the failure')
    writeFileSync(join(app.folder, 'files', 'north', 'run 7.run'), '7')
    await until(labels, found => found.includes('run 7'), 'the new file has no item')
  },
}, clean)
