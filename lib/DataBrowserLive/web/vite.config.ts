import { defineConfig } from 'vite'

// `npm run dev` serves the page on this fixed port, for a browser that the checks drive.
export default defineConfig({
  clearScreen: false,
  // The web client also opens below the address of a workspace, `http://127.0.0.1:4300/<token>/web/`.
  base: './',
  // The page also loads the web viewer of WgpuMakie, from outside this folder.
  server: { port: 1420, strictPort: true, fs: { allow: ['.', '../../WgpuMakie/web'] } },
})
