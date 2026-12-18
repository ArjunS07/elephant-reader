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
    if (savedPosition) return whenTallEnough(savedPosition.top).then(() => savedPosition)
    if (to.name === 'item') return false
    return { top: 0 }
  },
})

// Going back to a list restores where you were, but only once the list is
// long enough to scroll there; otherwise the browser clamps to the end of
// whatever has rendered so far. Gives up after a second.
function whenTallEnough(top: number): Promise<void> {
  const started = performance.now()
  return new Promise((resolve) => {
    const check = () => {
      const tall = document.documentElement.scrollHeight - window.innerHeight >= top
      if (tall || performance.now() - started > 1000) resolve()
      else requestAnimationFrame(check)
    }
    requestAnimationFrame(check)
  })
}

const TITLES: Record<string, string> = { feed: 'Feed', later: 'Later', read: 'Read', sources: 'Sources' }

// The reader sets its own title from the article once it loads.
router.afterEach((to) => {
  if (to.name === 'item') return
  const name = TITLES[String(to.name ?? '')]
  document.title = name ? `${name} | elephant` : 'elephant'
})

export default router
