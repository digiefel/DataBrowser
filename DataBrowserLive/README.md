# DataBrowserLive

DataBrowserLive is the Tauri client of DataBrowser: a desktop application that shows the views of
a workspace in windows. It connects to a running host through the runtime interface and keeps no
data of its own. The design is in
[the embeddable visualization plan](../docs/plans/DataBrowser%20embeddable%20visualization%20plan.md).

## Parts

| File | What it holds |
| --- | --- |
| `src/main.ts` | The shell: the tiling layout, windows, and keyboard focus |
| `src/runtime.ts` | The runtime client: `subscribe`, `scan` and `write` over a WebSocket |
| `src/renderer.ts` | The renderers of this client, one for each kind of view |
| `src/table.ts` | The renderer of the kind `table` |
| `src-tauri/` | The Tauri application: one OS window that loads the shell |
| `test/` | A mock host and a browser test |

The shell asks the host for the address `views` and shows a window for each view. A view whose
kind has no renderer shows the name of its kind. Alt with an arrow key moves the keyboard focus
between windows.

## Run

```bash
npm install
npm run tauri dev
```

The client connects to the host at `ws://127.0.0.1:8710/runtime`. Set `DATABROWSER_HOST` to use
another address:

```bash
DATABROWSER_HOST=ws://127.0.0.1:9000/runtime npm run tauri dev
```

Without a Julia host, `npm run mock-host` starts a mock host at the default address, with one
table of 100 000 rows.

The shell also runs in a browser: `npm run dev`, then open
`http://localhost:1420/?host=ws://127.0.0.1:8710/runtime`.

## Test

```bash
npm test
```

The test checks the types, then drives the shell in headless Chromium against the mock host. The
first run needs the browser of Playwright: `npx playwright install chromium`.

## Add a renderer

A renderer draws one kind of view into an element, and reaches the workspace only through `rt`:

```ts
import { renderer } from './renderer'

export default renderer('text', (el, rt, view) => {
  rt.subscribe(view.inputs.text, async () => {
    const batch = await rt.scan(view.inputs.text)
    el.textContent = String(batch.table.getChildAt(0)?.get(0))
  })
})
```

Import the file in `src/main.ts`, as `table.ts` is.
