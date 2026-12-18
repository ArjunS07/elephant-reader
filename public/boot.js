// Runs before the first paint (index.html loads it without defer): applies the
// reading preferences src/lib/preferences.ts saved last time, so a reload
// doesn't flash the default warm theme while the server's copy loads.
// The CSP allows only scripts from this origin, so this can't be inline.
(function () {
  var root = document.documentElement
  try {
    var prefs = JSON.parse(localStorage.getItem('elephant:prefs') || 'null')
    if (!prefs) return
    var theme = prefs.theme
    if (theme === 'auto') theme = matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'warm'
    if (theme === 'light' || theme === 'warm' || theme === 'dark') root.dataset.theme = theme
    if (typeof prefs.fontFamily === 'string') root.dataset.font = prefs.fontFamily
    if (prefs.align === 'left' || prefs.align === 'center') root.dataset.align = prefs.align
    if (typeof prefs.fontSize === 'number') root.style.setProperty('--reading-size', prefs.fontSize + 'px')
    if (typeof prefs.lineHeight === 'number') root.style.setProperty('--reading-leading', String(prefs.lineHeight))
    if (typeof prefs.letterSpacing === 'number') root.style.setProperty('--reading-tracking', prefs.letterSpacing + 'em')
    if (typeof prefs.column === 'string' && /^\d+px$/.test(prefs.column)) root.style.setProperty('--column', prefs.column)
    var colors = { light: '#ffffff', warm: '#f8f2e2', dark: '#19181f' }
    var meta = document.querySelector('meta[name="theme-color"]')
    if (meta && colors[theme]) meta.setAttribute('content', colors[theme])
  } catch {
    // Storage blocked: the defaults apply, as before.
  }
})()
