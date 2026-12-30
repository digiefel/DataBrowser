// Checks every command of the windows, by its keys, and every way to move and resize a window with the
// mouse, against the Julia host `features.jl`. Run with `npm test`, or alone, with a part of the
// name of a step to run only the steps that hold it.

import { strict as assert } from 'node:assert'
import { readdirSync, readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { build } from 'vite'
import { openApp, run } from './app.mjs'

const app = await openApp('features.jl')
const { page, rt, window, focus, until, choose, value } = app
const press = key => page.keyboard.press(key)
const LAYOUT = 'client/DataBrowserLive/layout'

// The place of each window on the screen, by its id: [left, top, width, height] in pixels.
const places = () => page.evaluate(() => Object.fromEntries([...document.querySelectorAll('db-window')]
  .filter(window => window.offsetWidth)
  .map(window => [window.dataset.id, ['x', 'y', 'width', 'height'].map(side => Math.round(window.getBoundingClientRect()[side]))])))
const same = (a, b) => JSON.stringify(Object.entries(a).sort()) === JSON.stringify(Object.entries(b).sort())
const focused = () => page.evaluate(() => document.querySelector('db-window.focused')?.dataset.id)
const views = async () => (await value('views')).map(view => view.id).sort()
const label = id => window(id).locator('header .view').textContent()

// Before each step, the four windows of the project fill the screen, two by two.
const start = await places()
const layout = await value(LAYOUT)
const kept = await views()

// Run `change`, which changes the windows, then undo it and do it again, and undo it in the end. The
// result is the place of each window after the change.
const changes = async change => {
  const before = await places()
  await change()
  const after = await until(places, now => !same(now, before), 'no window changed')
  await press('ControlOrMeta+z')
  await until(places, now => same(now, before), 'undo did not bring the windows back')
  await press('ControlOrMeta+Shift+z')
  await until(places, now => same(now, after), 'redo did not change the windows again')
  await press('ControlOrMeta+z')
  await until(places, now => same(now, before), 'a second undo did not bring the windows back')
  // The host removes a view after its window is gone.
  await until(views, now => now.join() === kept.join(), 'undo left other views in the workspace')
  return after
}

// Drag from the point [x, y] of the page to another.
const drag = async (from, to) => {
  await page.mouse.move(...from)
  await page.mouse.down()
  await page.mouse.move(...to, { steps: 5 })
  await page.mouse.up()
  assert.equal(await page.evaluate(() => String(getSelection())), '', 'the drag selected text')
}
// The middle of a title bar has no button.
const title = id => [start[id][0] + start[id][2] / 2, start[id][1] + 12]
const middle = id => [start[id][0] + start[id][2] / 2, start[id][1] + start[id][3] / 2]

await run(app, {
  // Alt and a direction, as a letter or as an arrow key, move the focus to the window on that side.
  'focus a neighbour': async () => {
    for (const keys of [['l', 'j', 'h', 'k'], ['ArrowRight', 'ArrowDown', 'ArrowLeft', 'ArrowUp']]) {
      await focus('w-tree')
      for (const [i, id] of ['w-table', 'w-plot', 'w-data', 'w-tree'].entries()) {
        await press(`Alt+${keys[i]}`)
        assert.equal(await focused(), id)
      }
    }
    // Nothing is above or left of the first window.
    await press('Alt+k')
    await press('Alt+h')
    assert.equal(await focused(), 'w-tree')
  },

  'swap with a neighbour': async () => {
    for (const [key, id] of [['l', 'w-table'], ['ArrowRight', 'w-table'], ['j', 'w-data'], ['ArrowDown', 'w-data']]) {
      await focus('w-tree')
      const after = await changes(() => press(`Alt+Shift+${key}`))
      assert.deepEqual([after['w-tree'], after[id]], [start[id], start['w-tree']])
    }
    for (const [key, id] of [['h', 'w-data'], ['k', 'w-table']]) {
      await focus('w-plot')
      const after = await changes(() => press(`Alt+Shift+${key}`))
      assert.deepEqual([after['w-plot'], after[id]], [start[id], start['w-plot']])
    }
  },

  'move a border with the keyboard': async () => {
    await focus('w-tree')
    assert.ok((await changes(() => press('Control+Alt+l')))['w-tree'][2] > start['w-tree'][2])
    assert.ok((await changes(() => press('Control+Alt+h')))['w-tree'][2] < start['w-tree'][2])
    assert.ok((await changes(() => press('Control+Alt+j')))['w-tree'][3] > start['w-tree'][3])
    assert.ok((await changes(() => press('Control+Alt+k')))['w-tree'][3] < start['w-tree'][3])
  },

  'split a window': async () => {
    for (const id of ['w-tree', 'w-table', 'w-data', 'w-plot']) {
      await focus(id)
      const right = await changes(() => press('Alt+v'))
      assert.equal(right[id][3], start[id][3])
      assert.ok(right[id][2] < start[id][2])
      await focus(id)
      const below = await changes(() => press('Alt+s'))
      assert.equal(below[id][2], start[id][2])
      assert.ok(below[id][3] < start[id][3])
    }
  },

  // The view goes away with its window, also when other views follow its selection, and comes back with it.
  'close a window': async () => {
    for (const id of ['w-tree', 'w-table', 'w-data', 'w-plot']) {
      await focus(id)
      assert.ok(!(id in (await changes(() => press('Alt+q')))))
      await window(id).locator('.view').waitFor()
    }
    assert.equal(await page.locator('.tree-line.selected .tree-label').textContent(), 'run 1')
  },

  'close every window, then open one': async () => {
    await focus('w-tree')
    for (let left = 3; left >= 0; left--) {
      await press('Alt+q')
      await until(places, now => Object.keys(now).length === left, 'the window did not close')
    }
    await page.locator('.blank').click()
    await choose('tree')
    await page.locator('.tree-line').first().waitFor()
    for (let undone = 0; undone < 5; undone++) await press('ControlOrMeta+z')
    await until(places, now => same(now, start), 'undo did not bring the windows back')
    assert.deepEqual(await until(views, now => now.length === kept.length, 'the views did not come back'), kept)
  },

  'zoom a window': async () => {
    await focus('w-plot')
    await press('Alt+z')
    await until(places, now => Object.keys(now).join() === 'w-plot' && now['w-plot'][2] > start['w-plot'][2] * 1.9, 'the window did not fill the screen')
    const button = window('w-plot').locator('header [data-command="window.zoom"]')
    assert.equal(await button.evaluate(shown => getComputedStyle(shown).opacity), '1', 'the button does not show')
    await button.click()
    await until(places, now => same(now, start), 'the windows did not come back')
  },

  'rename a window': async () => {
    await focus('w-table')
    await press('Alt+n')
    await press('ControlOrMeta+a')
    await page.keyboard.type('My items')
    await press('Enter')
    await until(() => value('view/table/label'), text => text === 'My items', 'the workspace did not get the label')
    // A list of the views read just before the change shows the old label until the next list arrives.
    await until(() => label('w-table'), text => text === 'My items', 'the window did not show the label')
    // Escape leaves the label.
    const [x, y] = title('w-table')
    await page.mouse.dblclick(x, y)
    await page.keyboard.type('Another')
    await press('Escape')
    assert.equal(await label('w-table'), 'My items')
    // An empty label gives back the name of the view.
    await page.mouse.dblclick(x, y)
    await press('ControlOrMeta+a')
    await press('Backspace')
    await press('Enter')
    await until(() => label('w-table'), text => text === 'Items', 'the name of the view did not come back')
  },

  // A second window on the same view: the view stays while one of them shows it.
  'mirror a window': async () => {
    await focus('w-tree')
    await changes(async () => {
      await press('Alt+p')
      await choose('Mirror')
    })
  },

  'move a window with the mouse': async () => {
    // In the middle of another window it takes its place, and near a side it goes beside it.
    const swapped = await changes(() => drag(title('w-tree'), middle('w-plot')))
    assert.deepEqual([swapped['w-tree'], swapped['w-plot']], [start['w-plot'], start['w-tree']])
    const [x, y, width, height] = start['w-plot']
    const beside = await changes(() => drag(title('w-tree'), [x + width * 0.9, y + height / 2]))
    assert.ok(beside['w-tree'][0] > beside['w-plot'][0] && beside['w-tree'][1] === beside['w-plot'][1])
    // At the edge of the screen it takes that half of the screen.
    const edge = await changes(() => drag(title('w-tree'), [1195, 300]))
    assert.ok(edge['w-tree'][2] > 590 && edge['w-tree'][3] > start['w-tree'][3] * 1.9)
    // Escape during the drag leaves the windows.
    await page.mouse.move(...title('w-tree'))
    await page.mouse.down()
    await page.mouse.move(...middle('w-plot'), { steps: 5 })
    await press('Escape')
    await page.mouse.up()
    assert.ok(same(await places(), start))
  },

  'move a border with the mouse': async () => {
    const [x, y, width] = start['w-tree']
    // The middle of the space between the window and the one at its right.
    const border = (x + width + start['w-table'][0]) / 2
    const after = await changes(() => drag([border, y + 100], [border + 150, y + 100]))
    assert.ok(Math.abs(after['w-tree'][2] - width - 150) < 5, `the window is ${after['w-tree'][2]} wide`)
  },

  // Each kind of view opens in the place of the view of the window, and undo brings the earlier view back.
  'open each view': async () => {
    for (const kind of ['tree', 'metadata', 'makie', 'grafico', 'code', 'PageView', 'TextView', 'ImageView', 'SmartView', 'TableView', 'StructureView']) {
      await focus('w-data')
      await press('Alt+o')
      await choose(kind)
      await until(views, now => !now.includes('data') && now.length === kept.length, `no view of the kind ${kind} opened`)
      await press('ControlOrMeta+z')
      await until(views, now => now.join() === kept.join(), `undo did not bring the view back after ${kind}`)
    }
  },

  // The palette lists every command, and runs the one that the user picks.
  'command palette': async () => {
    await focus('w-tree')
    await press('Alt+p')
    const listed = await page.locator('db-picker li').count()
    await press('Escape')
    assert.ok(listed >= 27, `the palette lists ${listed} commands`)
    await press('Alt+p')
    await choose('Focus right')
    assert.equal(await focused(), 'w-table')
  },

  // A click on the button of an input lists the selections that the view can follow.
  'choose where a view takes its items from': async () => {
    const source = () => window('w-plot').locator('header .wire span').textContent()
    for (const [typed, shown] of [['Follow Items', 'Items'], ['keep', 'fixed'], ['Follow Tree', 'Tree']]) {
      await window('w-plot').locator('header .wire').click()
      await choose(typed)
      await until(source, text => text === shown, `the plot does not take its items from ${shown}`)
    }
  },

  // Whatever a view draws, and wherever it places it, stays in the content of its window.
  'content stays in its window': async () => {
    await focus('w-table')
    const above = await window('w-table').evaluate(shown => {
      const cover = document.createElement('div')
      cover.style.cssText = 'position: fixed; inset: -100vh -100vw; z-index: 2147483647'
      shown.querySelector(':scope > div').append(cover)
      const { left, right, top, bottom } = shown.querySelector(':scope > div').getBoundingClientRect()
      const on = (x, y) => document.elementFromPoint(x, y) === cover
      const found = { inside: on((left + right) / 2, (top + bottom) / 2), title: on((left + right) / 2, top - 5), left: on(left - 9, (top + bottom) / 2), below: on((left + right) / 2, bottom + 9) }
      cover.remove()
      return found
    })
    assert.deepEqual(above, { inside: true, title: false, left: false, below: false })
  },

  // The windows show each theme of the list while the user goes through it, then the one that the user picks. A project has themes
  // of its own, and the windows follow each change of their files.
  'choose a theme': async () => {
    const THEME = 'client/DataBrowserLive/theme'
    const part = name => page.evaluate(name => getComputedStyle(document.documentElement).getPropertyValue(name), name)
    const color = () => page.evaluate(() => getComputedStyle(document.body).color)
    const background = () => page.evaluate(() => getComputedStyle(document.body).backgroundColor)
    const space = async () => (now => now['w-table'][0] - now['w-tree'][0] - now['w-tree'][2])(await places())
    const open = async () => {
      await press('Alt+p')
      await page.keyboard.type('Choose theme')
      await press('Enter')
      await page.locator('db-picker input[placeholder="Theme"]').waitFor()
    }
    const usual = await part('--focus-shadow')
    await open()
    await page.keyboard.type('outline')
    await until(() => part('--focus-shadow'), now => now !== usual, 'the windows do not show the theme under the cursor')
    await press('Escape')
    assert.equal(await part('--focus-shadow'), usual)
    await open()
    await choose('dark')
    await until(() => value(THEME), text => text === '"dark"', 'the workspace did not get the theme')
    await until(background, now => now === 'rgb(21, 22, 26)', 'the windows are not dark')
    // `light` and `dark` stay whatever the system has, and `system` follows it.
    await page.emulateMedia({ colorScheme: 'dark' })
    await rt.write(THEME, 'light')
    await until(background, now => now === 'rgb(255, 255, 255)', 'the windows are not light')
    await rt.write(THEME, 'system')
    await until(background, now => now === 'rgb(21, 22, 26)', 'the windows do not follow the system')
    await page.emulateMedia({ colorScheme: 'light' })
    await rt.write('file/themes/red.json', '{ "text": "#ff0000", "gap": "20px" }')
    await rt.write(THEME, 'red')
    await until(space, now => now === 20, 'the windows do not lie 20 pixels apart')
    await until(color, now => now === 'rgb(255, 0, 0)', 'the text is not red')
    await rt.write('file/themes/red.json', '{ "gap": "10px" }')
    await until(space, now => now === 10, 'the windows do not follow the file')
    await until(color, now => now !== 'rgb(255, 0, 0)', 'the text keeps a color that the file no longer has')
    await rt.write(THEME, 'system')
    await until(places, now => same(now, start), 'the first theme did not come back')
  },

  // The build rewrites style sheets for older browsers. The desktop app shows the built ones, where a theme still has to keep the
  // light mode on a dark system.
  'a built style sheet keeps the light mode': async () => {
    const { output } = await build({ root: fileURLToPath(new URL('..', import.meta.url)), logLevel: 'error', build: { write: false } })
    const other = await page.context().browser().newPage()
    await other.emulateMedia({ colorScheme: 'dark' })
    await other.setContent(`<html style="color-scheme: light"><style>${output.filter(file => file.fileName.endsWith('.css')).map(file => file.source).join('\n')}</style><body></body></html>`)
    assert.equal(await other.evaluate(() => getComputedStyle(document.body).backgroundColor), 'rgb(255, 255, 255)')
    await other.close()
  },

  // A color or a font outside of appearance.css and colors.css would stay the same in every theme.
  'the style sheets take their look from the theme': async () => {
    const folder = new URL('../src/', import.meta.url)
    const fixed = readdirSync(folder).filter(file => file.endsWith('.css') && !['appearance.css', 'colors.css'].includes(file)).flatMap(file =>
      readFileSync(new URL(file, folder), 'utf8').split('\n').filter(line => /#[0-9a-f]{3,8}\b|\b(rgb|hsl)\(|light-dark|sans-serif|: (white|black)/i.test(line)).map(line => `${file}: ${line.trim()}`))
    assert.deepEqual(fixed, [])
  },

  // The shapes and spaces of a theme are designed together, so a theme that changes only some of them would mix two designs.
  'a theme changes the whole design or only colors': async () => {
    const parts = Array.from(readFileSync(new URL('../src/appearance.css', import.meta.url), 'utf8').matchAll(/^ *--([\w-]+):/gm), found => found[1]).sort()
    const folder = new URL('../themes/', import.meta.url)
    for (const file of readdirSync(folder)) {
      const changed = Object.keys(JSON.parse(readFileSync(new URL(file, folder), 'utf8'))).filter(part => parts.includes(part)).sort()
      if (changed.length) assert.deepEqual(changed, parts, file)
    }
  },

  // A page that loads again finds the windows as they were.
  'reload the page': async () => {
    await focus('w-tree')
    await press('Control+Alt+l')
    const before = await until(places, now => !same(now, start), 'the border did not move')
    await until(() => value(LAYOUT), text => text !== layout, 'the workspace did not get the layout')
    await page.reload()
    await page.locator('.tree-line').first().waitFor()
    await until(places, now => same(now, before), 'the windows are elsewhere after the reload')
    await rt.write(LAYOUT, JSON.parse(layout))
    await until(places, now => same(now, start), 'the page did not follow the layout of the workspace')
  },
})
