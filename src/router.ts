import { createRouter, createWebHistory } from 'vue-router'

const router = createRouter({
  history: createWebHistory(),
  routes: [
    { path: '/', redirect: '/feed' },
    { path: '/feed/:day?', name: 'feed', component: () => import('./views/FeedView.vue') },
    { path: '/later', name: 'later', component: () => import('./views/LaterView.vue') },
    { path: '/read', name: 'read', component: () => import('./views/ReadView.vue') },
    { path: '/sources', name: 'sources', component: () => import('./views/SourcesView.vue') },
    { path: '/item/:id', name: 'item', component: () => import('./views/ItemView.vue') },
    { path: '/:pathMatch(.*)*', redirect: '/feed' },
  ],
  scrollBehavior(to, _from, savedPosition) {
    if (savedPosition) return savedPosition
    if (to.name === 'item') return false
    return { top: 0 }
  },
})

const TITLES: Record<string, string> = { feed: 'Feed', later: 'Later', read: 'Read', sources: 'Sources' }

// The reader sets its own title from the article once it loads.
router.afterEach((to) => {
  if (to.name === 'item') return
  const name = TITLES[String(to.name ?? '')]
  document.title = name ? `${name} · elephant` : 'elephant'
})

export default router
