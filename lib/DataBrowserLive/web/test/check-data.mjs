// Checks how the data windows show values of each type, and the REPL, the plots, the plot editor and the
// code window, against the Julia host `features.jl`. Run with `npm test`, or alone, with a part of
// the name of a step to run only the steps that hold it.

import { strict as assert } from 'node:assert'
import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { openApp, run } from './app.mjs'

const app = await openApp('features.jl')
const { page, ws, window, focus, until, box, choose, value } = app
const press = key => page.keyboard.press(key)
const tree = window('w-tree')
const data = window('w-data')
const select = async (text, modifiers = []) => {
  await tree.locator('.tree-line', { has: page.getByText(text, { exact: true }) }).click({ modifiers })
  await data.locator('.value-label', { hasText: text }).waitFor()
}
// Show the value as the data view `name` does, chosen from the list of the views that can show it.
const showAs = async name => {
  await data.locator('.value-pick').click()
  await choose(name)
}
const picks = text => until(() => data.locator('.value-pick').textContent(), found => found.startsWith(text), `the data window does not use ${text}`)
const rows = async within => (await within.locator('.rows .row').allInnerTexts()).map(text => text.split('\n'))

// The canvas `canvas`, as PNG text, once two pictures in a row are the same and differ from `before`.
const picture = async (canvas, before = '') => {
  await canvas.waitFor({ timeout: 40000 })
  let last = ''
  return until(async () => {
    // A plot of other items can have a new canvas, which replaces the old one.
    const png = await canvas.screenshot().then(bytes => bytes.toString('base64'), () => '')
    const still = png && png === last && png !== before
    last = png
    return still ? png : ''
  }, png => png !== '', 'the plot did not change').catch(error => { throw new Error(error.message.slice(0, 60)) })
}

// Each plot shows at once, so that no step takes a picture on the way from one plot to the next.
await ws.write('config', { plot_transition_s: 0 })

await run(app, {
  'a table': async () => {
    await select('run 1')
    await picks('TableView')
    // The client can draw the rows again while the check reads them, which gives a text without the columns.
    await until(() => rows(data), found => found[1]?.join() === '2,0.1,0.1', 'the second row has other values')
  },

  // The rows selected in a data window: with a click, Shift, Cmd or Ctrl, a drag, every row, none.
  'select rows of the data': async () => {
    await select('run 1')
    const row = i => data.locator('.rows .row').nth(i)
    const chosen = () => data.locator('.rows .row.selected > .index').allTextContents()
    const shows = (expected, what) => until(chosen, found => found.join() === expected.join(), what)
    await row(1).click()
    await shows(['2'], 'a click did not select the row')
    await row(3).click({ modifiers: ['Shift'] })
    await shows(['2', '3', '4'], 'Shift did not select the rows between')
    await row(2).click({ modifiers: ['ControlOrMeta'] })
    await shows(['2', '4'], 'the row did not leave the selection')
    const [from, to] = [await box(row(4)), await box(row(6))]
    await page.mouse.move(from.x + 200, from.y + 10)
    await page.mouse.down()
    await page.mouse.move(to.x + 200, to.y + 10, { steps: 4 })
    await page.mouse.up()
    await shows(['5', '6', '7'], 'the drag did not select the rows')
    await until(() => value('views/data/output/selection'), found => found !== undefined, 'the workspace did not get the selection')
    await press('ControlOrMeta+a')
    await until(chosen, found => found.length === 11, 'not every row is selected')
    await press('Escape')
    await shows([], 'Escape did not clear the selection')
    // The workspace makes the selected rows a subitem of the item, whose cells the view marks when it shows the item again.
    await row(3).click()
    await until(() => ws.read(`items/${encodeURIComponent('files/north/run 1.run')}/subitems`), reply => reply.subitems.length === 1, 'the item has no subitem')
    await select('number')
    await until(() => data.locator('.rows .row').count(), count => count === 0, 'the view still shows the rows')
    await select('run 1')
    await until(() => data.locator('.rows .row > .index.marked').allTextContents(), found => found.join() === '4', 'the view does not mark the cells of the subitem')
    await data.locator('.rows .row').first().click()
    await press('Escape')
    await shows([], 'the selection did not clear')
  },

  'an array as numbers and as an image': async () => {
    await select('image')
    const first = await data.locator('.value-pick').textContent()
    await showAs('TableView')
    await picks('TableView')
    await until(() => rows(data), found => found[1]?.slice(0, 3).join() === '2,3,4', 'the numbers of the array do not show')
    await showAs('ImageView')
    await picks('ImageView')
    const canvas = data.locator('.value-body canvas')
    await canvas.waitFor()
    assert.deepEqual(await canvas.evaluate(canvas => [canvas.width, canvas.height]), [30, 20])
    await showAs('Automatic')
    await picks(first)
  },

  // A long text loads its next part when the user scrolls to the end of the first one.
  'a long text': async () => {
    await select('text')
    const body = data.locator('.value-body')
    await until(() => body.innerText(), text => text.startsWith('line 1\nline 2\n'), 'the text does not show')
    await until(async () => {
      await body.evaluate(element => (element.scrollTop = element.scrollHeight))
      return (await body.innerText()).trimEnd().split('\n').at(-1)
    }, last => last === 'line 5000', 'the end of the text does not show')
  },

  'a number, bytes and a page': async () => {
    await select('number')
    await until(() => data.locator('.value-scalar').textContent(), text => text === '42', 'the number does not show')
    await select('page')
    await data.frameLocator('iframe').getByText('A page').waitFor()
    await select('bytes')
    await until(() => data.locator('.value-body').innerText(), text => text.includes('00 01 02 03'), 'the bytes do not show')
  },

  // A field that holds more than a short value opens, and stays open after another item was selected.
  'the fields of a structure': async () => {
    await select('settings')
    const field = name => data.locator('.value-field', { hasText: new RegExp(`^▸?${name}`) }).first()
    await until(() => field('gain').innerText(), text => /gain\s*2/.test(text), 'the short field does not show its value')
    await field('inside').locator('.value-twisty').first().click()
    await field('offset').waitFor()
    await until(() => field('offset').innerText(), text => /offset\s*0\.5/.test(text), 'the open field does not show its value')
    await field('steps').locator('.value-twisty').first().click()
    await until(() => data.innerText(), text => /1[^]*2[^]*3[^]*4/.test(text.split('steps').at(-1)), 'the vector in the field does not show')
    await select('number')
    await select('settings')
    await field('offset').waitFor()
  },

  'several items at once': async () => {
    await select('run 1')
    await select('number', ['ControlOrMeta'])
    await select('text', ['ControlOrMeta'])
    assert.equal(await data.locator('.value-item').count(), 3)
    // Nothing selected shows no item.
    await tree.locator('.tree-line.selected').first().click({ modifiers: ['ControlOrMeta'] })
    await until(() => data.locator('.value-item').count(), count => count === 2, 'the item did not leave the data window')
  },

  // The user picks one of the choices for the code of a view in its title bar: a merge of the items into one table, or a merge that also sorts it.
  'the code of a data view': async () => {
    await select('run 1')
    await select('run 2', ['ControlOrMeta'])
    writeFileSync(join(app.folder, 'merge.jl'), 'items -> reduce(vcat, data.(items))')
    writeFileSync(join(app.folder, 'sort.jl'), 'items -> sort(reduce(vcat, data.(items)), :signal; rev=true)')
    await ws.write('views/data/code', [{ address: 'files/merge.jl' }, { address: 'files/sort.jl' }])
    // The title bar shows the picked choice, and a click on it lists them.
    const choice = window('w-data').locator('header .choice')
    await until(() => choice.textContent(), text => text === 'merge.jl', 'the title bar does not show the first choice')
    await choice.click()
    await page.locator('db-picker li', { hasText: 'sort.jl' }).click()
    await until(() => choice.textContent(), text => text === 'sort.jl', 'the title bar does not show the picked choice')
    await until(() => rows(data), found => found[0]?.join() === '1,1,2' && found[1]?.join() === '2,0.9,1.8', 'the window does not show the sorted table')
    assert.equal(await data.locator('.value-item').count(), 1)
    await ws.write('views/data/code', null)
    await until(() => data.locator('.value-item').count(), count => count === 2, 'the window does not show the items again')
  },

  // A plot of two items, one of which failed, draws the other, and the title of its window says so.
  'an item that failed': async () => {
    const [failed] = await value('failed')
    const [{ id }] = await value('views/data/input/items')
    const notice = window('w-plot').locator('header .notice')
    await ws.write('views/plot/input/items', [id, failed.id].map(id => `items/${encodeURIComponent(id)}`))
    await until(() => notice.textContent(), text => text === 'Left out 1 failed item', 'the window does not say that an item failed')
    assert.match(await notice.getAttribute('title'), /no number/)
    await picture(window('w-plot').locator('canvas'))
    await ws.write('views/plot/input/items', 'views/tree/output/selection')
    await until(() => notice.textContent(), text => text === '', 'the window still says that an item failed')
  },

  // Quick changes of the selection end with the data and the plot of the last one.
  'select quickly': async () => {
    await select('run 1')
    for (let i = 0; i < 30; i++) await press(i % 3 === 2 ? 'ArrowUp' : 'ArrowDown')
    // Two steps down and one up, again and again, end one item above the last.
    await until(() => data.locator('.value-label').allTextContents(), found => found.join() === 'settings', 'the data window does not show the last item selected')
  },

  'a plot follows the selection': async () => {
    await select('run 1')
    const one = await picture(window('w-plot').locator('canvas'))
    await select('run 4', ['ControlOrMeta'])
    const two = await picture(window('w-plot').locator('canvas'), one)
    assert.notEqual(one, two)
    // No plot fits a number, and the window says so.
    await select('number')
    await until(() => window('w-plot').locator('.plot').innerText(), text => /no plot/i.test(text), 'the window does not say that no plot fits')
  },

  // On the way from one plot to the next, the window shows pictures that are neither of the two.
  'a plot turns into the next': async () => {
    const canvas = window('w-plot').locator('canvas')
    const plots = {}
    // Without items, the window has no plot, so the next picture is not one of the plot from before.
    await ws.write('views/tree/state/selection', [])
    await canvas.waitFor({ state: 'detached' })
    await select('run 1')
    plots['run 1'] = await picture(canvas)
    await select('run 2')
    plots['run 2'] = await picture(canvas, plots['run 1'])
    // A plot can have a time of its own, while the others show at once.
    await ws.write('views/plot/state/plot_transition_s', 1)
    // The first transition can end before the browser has compiled its shaders, so the check goes back and forth.
    let next = 'run 1'
    await until(async () => {
      // A plot that showed for less than the time of a transition gives way to the next one at once.
      await page.waitForTimeout(1200)
      await select(next)
      const seen = new Set()
      while (!seen.has(plots[next])) seen.add(await canvas.screenshot().then(bytes => bytes.toString('base64')))
      next = next === 'run 1' ? 'run 2' : 'run 1'
      return seen.size
    }, count => count > 2, 'the plot does not turn into the next one')
    await ws.write('views/plot/state/plot_transition_s', null)
  },

  // The rectangle tool of a plot selects the rows of the data in it, which every table of that data marks.
  'a rectangle in a plot selects rows': async () => {
    await select('run 1')
    const canvas = window('w-plot').locator('canvas')
    await picture(canvas)
    const { x, y, width, height } = await box(canvas)
    const { mouse } = page
    // The tool is the second of the four buttons at the top right.
    await mouse.move(x + width / 2, y + height / 2)
    await mouse.click(x + width - 6 - 2.5 * 26, y + 6 + 13)
    await mouse.move(x + width * 0.4, y + height * 0.15)
    await mouse.down()
    await mouse.move(x + width * 0.7, y + height * 0.8, { steps: 5 })
    await mouse.up()
    const marked = () => data.locator('.rows .row').evaluateAll(all => all.map((row, i) => row.firstElementChild?.classList.contains('marked') ? i : -1).filter(i => i >= 0))
    const found = await until(marked, found => found.length > 0, 'the table marks no rows')
    // The signal of the run rises steadily, so the rows in the rectangle follow each other.
    assert.ok(found.length < 11 && found.at(-1) - found[0] === found.length - 1, `the table marks the rows ${found}`)
    // A click beside the points ends the selection.
    await mouse.click(x + width * 0.3, y + height * 0.2)
    await until(marked, found => found.length === 0, 'the table still marks rows')
    // The first button makes a drag zoom again.
    await mouse.click(x + width - 6 - 3.5 * 26, y + 6 + 13)
  },

  // The Run button of a plot: the plot keeps its figure when the user selects another item, until a click on Run.
  'a plot that runs once': async () => {
    const plot = window('w-plot')
    const button = plot.locator('header .run')
    const mode = plot.locator('header [data-command="view.continuous"]')
    const state = () => ws.read('views/plot/run').then(({ mode, state }) => `${mode} ${state}`)
    await select('run 1')
    await picture(plot.locator('canvas'))
    await mode.click()
    await until(state, found => found === 'single current', 'the plot did not run once')
    // The frame of the focused window is in the picture.
    await focus('w-tree')
    const kept = await picture(plot.locator('canvas'))
    await select('run 4')
    await until(() => button.getAttribute('class'), found => found.includes('behind'), 'the button does not show that the plot is behind')
    assert.equal(await plot.locator('canvas').screenshot().then(bytes => bytes.toString('base64')), kept)
    await button.click()
    await focus('w-tree')
    await picture(plot.locator('canvas'), kept)
    await until(state, found => found === 'single current', 'the plot is not up to date after its run')
    await mode.click()
    await button.waitFor({ state: 'hidden' })
    await select('run 1')
    await until(state, found => found === 'continuous current', 'the plot does not run at each change again')
  },

  // The REPL runs in the process of the workspace, so it has its variables.
  'the REPL': async () => {
    await focus('w-table')
    await press('Alt+r')
    const terminal = page.locator('db-window.focused')
    await until(() => terminal.locator('.kind').textContent(), kind => kind === 'terminal', 'no REPL opened')
    const id = await until(async () => JSON.stringify(JSON.parse(await value('clients/DataBrowserLive/layout'))).match(/repl\/([^"]+)/)?.[1], found => found, 'the layout has no REPL')
    const printed = async () => Buffer.from((await ws.read(`terminal/${id}/output`, { range: [0, 1 << 20] }).catch(() => ({}))).bytes ?? []).toString()
    // The keys pressed before the prompt shows reach the REPL too.
    await page.keyboard.type('write(joinpath(folder, "n"), string(length(workspace.items)))\n')
    await until(() => existsSync(join(app.folder, 'n')) && readFileSync(join(app.folder, 'n'), 'utf8'), text => /^\d+$/.test(text), 'the REPL did not run the first line')
    await page.keyboard.type('write(joinpath(folder, "x"), "é 日本")\n')
    await until(() => existsSync(join(app.folder, 'x')) && readFileSync(join(app.folder, 'x'), 'utf8'), text => text === 'é 日本', 'the letters did not reach Julia')
    // An error leaves the REPL running.
    await page.keyboard.type('error("oh no")\n')
    await until(printed, text => /ERROR.*oh no/.test(text), 'the REPL does not show the error')
    await page.keyboard.type('exit_code = 7 * 6\n')
    await until(printed, text => text.split('oh no').at(-1).includes('42'), 'the REPL stopped after the error')
    await press('Alt+q')
    await terminal.locator('.kind', { hasText: 'terminal' }).waitFor({ state: 'detached' })
  },

  // The button of a new code view lists the files of the project, folder by folder, and its wire lists the views.
  'the code of a file and of a view': async () => {
    mkdirSync(join(app.folder, 'code'))
    writeFileSync(join(app.folder, 'code', 'step.jl'), 'step(x) = x + 1\n')
    // The plot draws only an item that a plot fits.
    await select('run 1')
    await focus('w-data')
    await press('Alt+o')
    await choose('code')
    await window('w-data').getByTitle('Choose the file').click()
    await page.getByPlaceholder('File of the project').fill('code/')
    await press('Enter')
    await page.getByPlaceholder('File in code/').waitFor()
    await choose('step')
    await until(() => window('w-data').locator('pre').last().textContent().catch(() => ''), text => text === 'step(x) = x + 1', 'the view does not show the file')
    // The host says which parts are a number or a name of a function, and each kind has its own color.
    const parts = await window('w-data').locator('pre').last().locator('span').evaluateAll(spans => spans.map(span => [span.textContent, getComputedStyle(span).color]))
    const { step, 1: number } = Object.fromEntries(parts)
    assert.ok(step && number && step !== number, `the code has no colors: ${JSON.stringify(parts)}`)
    // The wire in the title bar shows the code of another view: a tree has none of the project, and a plot has the
    // call that registered it, in the file of the host.
    const code = () => window('w-data').locator('.code > div').innerText()
    const wire = async view => {
      await window('w-data').locator('header .wire').click()
      await choose(`Code of ${view}`)
    }
    await wire('Tree')
    await until(code, text => text.startsWith('No code of the project'), 'the view shows code for the tree')
    // The plot has its name once its window has drawn it.
    await window('w-plot').locator('header .view', { hasText: 'Signal' }).waitFor({ timeout: 40000 })
    await wire('Signal')
    await until(code, text => /features\.jl:\d+/.test(text) && text.includes('register_plot!(project, :run; label="Signal"'), 'the view does not show the code of the plot')
    // A click on an underlined variable shows its value below the line, for the items of the plot, and another click hides it.
    const variable = window('w-data').locator('.variable', { hasText: 'metadata' }).last()
    const value = window('w-data').locator('.inside')
    await variable.click()
    await until(() => value.innerText().catch(() => ''), text => text.includes('run 1.run'), 'the view does not show the value of the variable')
    await window('w-tree').getByText('run 2', { exact: true }).click()
    await until(() => value.innerText().catch(() => ''), text => text.includes('run 2.run'), 'the value does not follow the selection')
    await variable.click()
    await value.waitFor({ state: 'detached' })
    // A value that fits in one line stands at the end of the line of its variable.
    const axis = window('w-data').locator('.variable', { hasText: 'axis' })
    await axis.click()
    await window('w-data').locator('.line-value', { hasText: /^Axis/ }).waitFor()
    await axis.click()
    await window('w-tree').getByText('run 1', { exact: true }).click()
    await focus('w-data')
    await press('ControlOrMeta+z')
    await data.locator('.value-label').waitFor()
  },

  // A code view of a file shows what a variable got when the function ran for the selected item. With its Run button, the value waits for a click.
  'a variable in a file': async () => {
    const code = window('w-data')
    await select('run 1')
    await focus('w-data')
    await press('Alt+o')
    await choose('code')
    await code.getByTitle('Choose the file').click()
    await choose('reading')
    const value = code.locator('.line-value')
    const pick = label => window('w-tree').getByText(label, { exact: true }).click()
    await code.locator('.variable', { hasText: 'pulse' }).first().click()
    const shows = (text, what) => until(() => value.innerText().catch(() => ''), found => found === text, what)
    await shows('1', 'the view does not show the value for the selected item')
    await pick('run 4')
    await shows('4', 'the value does not follow the selection')
    await focus('w-data')
    await code.locator('header [data-command="view.continuous"]').click()
    await pick('run 2')
    await shows('Waits for Run', 'the value does not wait for a run')
    await code.locator('header .run').click()
    await shows('2', 'the run gave no value')
    await focus('w-data')
    await press('ControlOrMeta+z')
    await data.locator('.value-label').waitFor()
  },

  // To open a script does not run it. A click on Run does, and an error stands below its line.
  'a script': async () => {
    const file = join(app.folder, 'export.jl')
    const result = join(app.folder, 'total.txt')
    const text = `total = 0
for n in 1:3
    global total += n
end
write(joinpath(@__DIR__, "total.txt"), string(total))
`
    writeFileSync(file, text)
    const code = window('w-data')
    await focus('w-data')
    await press('Alt+o')
    await choose('code')
    await code.getByTitle('Choose the file').click()
    await choose('export')
    await code.locator('.variable', { hasText: 'total' }).last().click()
    await code.locator('.line-value', { hasText: 'Waits for Run' }).waitFor()
    if (existsSync(result)) throw new Error('the script ran by itself')
    await code.locator('header .run').click()
    await code.locator('.line-value', { hasText: '6' }).waitFor()
    if (readFileSync(result, 'utf8') !== '6') throw new Error('the script wrote another result')
    writeFileSync(file, text.replace('string(total)', 'string(totl)'))
    await code.locator('header .run').waitFor()
    await code.locator('.line-value', { hasText: 'Waits for Run' }).waitFor()
    await code.locator('header .run').click()
    await code.locator('.refused', { hasText: 'totl' }).waitFor()
    rmSync(file)
    rmSync(result)
    await focus('w-data')
    await press('ControlOrMeta+z')
    await data.locator('.value-label').waitFor()
  },

  // A click on a value in the code opens its widget, which changes the file of the code. Another click closes it.
  'the widgets in the code': async () => {
    const file = join(app.folder, 'code', 'look.jl')
    mkdirSync(join(app.folder, 'code'), { recursive: true })
    writeFileSync(file, 'look(; width=9, color=:crimson, grid=true, linestyle=:dash) = 1\n')
    const code = window('w-data')
    await focus('w-data')
    await press('Alt+o')
    await choose('code')
    await code.getByTitle('Choose the file').click()
    await page.getByPlaceholder('File of the project').fill('code/')
    await press('Enter')
    await page.getByPlaceholder('File in code/').waitFor()
    await choose('look')
    const constant = text => code.locator('.part', { hasText: text })
    const saved = (text, what) => until(() => readFileSync(file, 'utf8'), found => found.includes(text), what)
    await constant('9').click()
    // Every arrow key is one step, also while the host still handles the one before.
    await code.locator('.widget .field').click()
    for (let i = 0; i < 3; i++) await press('ArrowUp')
    await saved('width=12,', 'the field did not change the number in the file')
    // The slider ends at twice the value of before.
    await code.locator('.widget .slider').press('End')
    await saved('width=18,', 'the slider did not change the number in the file')
    // A drag changes the number too, and the file gets the value when the user lets go. The slider can now end at 36, whose middle is 18.
    const slider = await box(code.locator('.widget .slider'))
    await page.mouse.move(slider.x + slider.width - 8, slider.y + slider.height / 2)
    await page.mouse.down()
    await page.mouse.move(slider.x + 0.75 * slider.width, slider.y + slider.height / 2, { steps: 5 })
    await new Promise(done => setTimeout(done, 500))
    if (!readFileSync(file, 'utf8').includes('width=18,')) throw new Error('the drag changed the file before the user let go')
    await page.mouse.up()
    const number = await code.locator('.widget .field').inputValue()
    if (number === '18') throw new Error('the drag did not move the slider')
    await saved(`width=${number},`, 'the end of the drag did not save the value')
    if (await code.locator('.refused').count()) throw new Error(await code.locator('.refused').innerText())
    // An edit in an editor during a drag ends the drag, so its value reaches no other variable.
    const at = await box(code.locator('.widget .slider'))
    await page.mouse.move(at.x + 0.5 * at.width, at.y + at.height / 2)
    await page.mouse.down()
    const edited = `height = 9\n${readFileSync(file, 'utf8').replace(/width=\d+/, 'width=9')}`
    writeFileSync(file, edited)
    await until(() => code.innerText(), text => text.includes('height'), 'the view does not show the edit')
    await page.mouse.move(at.x + 0.2 * at.width, at.y + at.height / 2, { steps: 5 })
    await page.mouse.up()
    await new Promise(done => setTimeout(done, 500))
    if (readFileSync(file, 'utf8') !== edited) throw new Error(`the drag changed another part of the code: ${readFileSync(file, 'utf8')}`)
    writeFileSync(file, edited.replace('height = 9\n', ''))
    await until(() => code.innerText(), text => !text.includes('height'), 'the view does not show the second edit')
    if (await code.locator('.widget').count()) await code.locator('.part').first().click()
    await code.locator('.widget').waitFor({ state: 'detached' })
    await constant('true').click()
    await saved('grid=false,', 'a click did not turn the switch off')
    await constant(':crimson').click()
    await code.locator('.widget [title="teal"]').click()
    await saved('color=:teal,', 'the picker did not change the color in the file')
    await constant(':dash').click()
    await code.locator('.widget button', { hasText: /^dot$/ }).click()
    await saved('linestyle=:dot)', 'the list did not change the line style in the file')
    await focus('w-data')
    await press('ControlOrMeta+z')
    await data.locator('.value-label').waitFor()
  },

  // The plot editor builds a plot from the columns of the items, and saves it as a file of the project,
  // whose code opens beside the plot.
  'the plot editor': async () => {
    await select('run 1')
    await select('run 4', ['ControlOrMeta'])
    await focus('w-table')
    await press('Alt+o')
    await choose('grafico')
    const editor = window('w-table').locator('.editor canvas')
    let shown = await picture(editor)
    // Open the list of columns for x and choose `data.time`. Then choose `data.signal`, the first column,
    // for y in the same way.
    for (const [x, y] of [[170, 72], [170, 128], [170, 104], [170, 136]]) {
      await editor.click({ position: { x, y } })
      shown = await picture(editor, shown)
    }
    const plots = join(app.folder, 'plots')
    const code = await until(() => existsSync(plots) && readdirSync(plots).length && readFileSync(join(plots, readdirSync(plots)[0]), 'utf8'), text => text && /:data\.time/.test(text) && /:data\.signal/.test(text), 'the file of the plot does not hold the columns')
    // The line beside the editor resizes it.
    const width = async () => (await window('w-table').locator('.editor').boundingBox()).width
    const before = await width(), line = await window('w-table').locator('.divider').boundingBox()
    await page.mouse.move(line.x, line.y + 50)
    await page.mouse.down()
    await page.mouse.move(line.x - 40, line.y + 50, { steps: 4 })
    await page.mouse.up()
    await until(width, now => Math.abs(now - before - 40) <= 2, 'the editor does not follow its line')
    await window('w-table').locator('[title="Show the code of the plot"]').click()
    const opened = page.locator('db-window', { has: page.locator('.kind', { hasText: 'code' }) })
    // The text of the whole window, so that a failure says what the window shows instead.
    await until(() => opened.allInnerTexts(), ([text]) => text?.includes(code.trim()), 'the code window does not show the file')
  },
})
