import { defineConfig } from 'vite'

// Tauri loads the development server from this fixed port (see src-tauri/tauri.conf.json).
export default defineConfig({
  clearScreen: false,
  server: { port: 1420, strictPort: true },
})
