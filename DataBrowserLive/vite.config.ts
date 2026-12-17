import { defineConfig } from 'vite'

// Tauri loads the development server from this fixed port (see src-tauri/tauri.conf.json).
export default defineConfig({
  clearScreen: false,
  // The plots load the viewer of WgpuMakie from its package, beside this folder.
  server: { port: 1420, strictPort: true, fs: { allow: ['..'] } },
})
