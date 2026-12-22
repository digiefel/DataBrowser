import { defineConfig } from 'vite'

// `npm run dev` serves the page on this fixed port, for a browser that the checks drive.
export default defineConfig({
  clearScreen: false,
  // The licenses of the npm packages in the page, which go with each copy of it.
  build: { license: { fileName: 'licenses.md' } },
  // The page also loads the web viewer of WgpuMakie, from outside this folder.
  server: { port: 1420, strictPort: true, fs: { allow: ['.', '../../WgpuMakie/web'] } },
})
