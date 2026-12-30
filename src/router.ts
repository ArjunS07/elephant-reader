import { createRouter, createWebHistory } from 'vue-router'

const views = {
  feed: () => import('./views/FeedView.vue'),
  later: () => import('./views/LaterView.vue'),
  read: () => import('./views/ReadView.vue'),
  sources: () => import('./views/SourcesView.vue'),
  folder: () => import('./views/FolderView.vue'),
  item: () => import('./views/ItemView.vue'),
  tune: () => import('./views/TuneView.vue'),
}

// Loads every page's code once the app is idle, so opening an article is
// instant and works offline (the service worker keeps what was fetched).
export function preloadViews() {
  const run = () => { for (const load of Object.values(views)) void load().catch(() => undefined) }
  if (typeof window.requestIdleCallback === 'function') window.requestIdleCallback(run, { timeout: 4000 })
  else setTimeout(run, 1500)
}

const router = createRouter({
  history: createWebHistory(),
  routes: [
    { path: '/', redirect: '/feed' },
    { path: '/feed/:day?', name: 'feed', component: views.feed },
    { path: '/later', name: 'later', component: views.later },
    { path: '/read', name: 'read', component: views.read },
    { path: '/sources', name: 'sources', component: views.sources },
    { path: '/folders/:id', name: 'folder', component: views.folder },
    { path: '/item/:id', name: 'item', component: views.item },
    { path: '/tune', name: 'tune', component: views.tune },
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

const TITLES: Record<string, string> = { feed: 'Feed', later: 'Later', read: 'Read', sources: 'Sources', folder: 'Folder' }

// The reader sets its own title from the article once it loads.
router.afterEach((to) => {
  if (to.name === 'item') return
  const name = TITLES[String(to.name ?? '')]
  document.title = name ? `${name} | elephant` : 'elephant'
})

export default router
