import { defineConfig } from 'vite'

// `npm run dev` serves the page on this fixed port, for a browser that the checks drive.
export default defineConfig({
  clearScreen: false,
  // The web client also opens below the address of a workspace, `http://127.0.0.1:4300/<token>/web/`.
  base: './',
  // Safari 17.5 and Chrome 123 are the first with the CSS function `light-dark`. For older ones, the build would replace it with
  // colors that follow the mode of the system alone, so a theme could not keep the light or the dark mode.
  build: { cssTarget: ['safari17.5', 'chrome123'] },
  // The page also loads the web viewer of WgpuMakie, from outside this folder.
  server: { port: 1420, strictPort: true, fs: { allow: ['.', '../../WgpuMakie/web'] } },
})
