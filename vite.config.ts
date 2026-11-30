import vue from '@vitejs/plugin-vue'
import { defineConfig } from 'vite'

const apiPort = (process.env.PORT ?? '8080').replace(/^:/, '')

export default defineConfig({
  base: '/',
  appType: 'spa',
  plugins: [vue()],
  server: {
    host: '0.0.0.0',
    port: 4731,
    strictPort: true,
    proxy: {
      '/v1': `http://127.0.0.1:${apiPort}`,
    },
  },
})
