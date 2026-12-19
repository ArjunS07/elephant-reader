import { createApp } from 'vue'
import App from './App.vue'
import { registerOffline } from './lib/offline.ts'
import router, { preloadViews } from './router.ts'
import './styles.css'

createApp(App).use(router).mount('#app')
registerOffline()
preloadViews()
