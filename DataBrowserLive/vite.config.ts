import { defineConfig } from 'vite'

// `npm run dev` serves the page on this fixed port, for a browser that the checks drive.
export default defineConfig({
  clearScreen: false,
  server: { port: 1420, strictPort: true },
})
