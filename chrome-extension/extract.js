// Injected into the active tab after vendor/Readability.js. The value of the
// last expression is returned to the service worker by chrome.scripting.
//
// Readability runs here because it needs the live page. The cleaned article
// HTML goes to the server, which converts it to markdown with the same code
// as feeds and newsletters (internal/content).
;(() => {
  const MAX_HTML = 6_000_000 // the server reads at most 8 MB per ingest request
  const TRACKING = /^(utm_[a-z]+|fbclid|gclid|dclid|mc_cid|mc_eid|igshid|ref_src|_hsenc|_hsmid|mkt_tok)$/i

  const meta = (selector) => document.querySelector(selector)?.getAttribute('content')?.trim() || ''
  const squash = (text) => String(text || '').replace(/\s+/g, ' ').trim()

  function httpUrl(raw, base) {
    try {
      const url = new URL(raw, base)
      return url.protocol === 'http:' || url.protocol === 'https:' ? url : null
    } catch {
      return null
    }
  }

  function pageUrl() {
    const here = new URL(location.href)
    const canonical = httpUrl(document.querySelector('link[rel="canonical"]')?.getAttribute('href') || '', location.href)
    const bare = (host) => host.replace(/^www\./, '')
    // Some sites point canonical at their home page or a stale SPA route.
    // Trust it only on the same site, and not when it drops the whole path.
    const url =
      canonical && bare(canonical.hostname) === bare(here.hostname) && !(canonical.pathname === '/' && here.pathname !== '/')
        ? canonical
        : here
    for (const key of [...url.searchParams.keys()]) {
      if (TRACKING.test(key)) url.searchParams.delete(key)
    }
    url.hash = ''
    return url.href
  }

  // Readability drops elements whose class or id looks like page chrome.
  // Substack marks every section heading "header-anchor-post", which matches
  // its "header" pattern, so headings vanished. Headings carry no chrome
  // signal worth keeping: clear their class and id, and remove the
  // copy-link widgets some publishers nest inside them.
  //
  // Readability also deletes most image figures: the link around the image
  // (Substack's a.image-link) and a linked caption push the figure's link
  // density over its threshold. A bare <p><img></p> survives, so each figure
  // is rewritten as one, followed by its caption as a plain-text paragraph.
  function prepare(doc) {
    for (const heading of doc.querySelectorAll('h1, h2, h3, h4, h5, h6')) {
      heading.removeAttribute('class')
      heading.removeAttribute('id')
      for (const widget of heading.querySelectorAll('button, svg, .header-anchor-parent')) widget.remove()
    }
    for (const figure of doc.querySelectorAll('figure')) {
      const images = [...figure.querySelectorAll('img')]
      if (!images.length || figure.querySelector('table, pre, blockquote')) continue
      const caption = squash(figure.querySelector('figcaption')?.textContent)
      const replacement = []
      for (const img of images) {
        const source = img.closest('picture')?.querySelector('source[srcset]')
        if (!img.getAttribute('srcset') && source) img.setAttribute('srcset', source.getAttribute('srcset'))
        img.removeAttribute('class')
        const p = doc.createElement('p')
        p.append(img)
        replacement.push(p)
      }
      if (caption) {
        const p = doc.createElement('p')
        const em = doc.createElement('em')
        em.textContent = caption
        p.append(em)
        replacement.push(p)
      }
      // Substack nests the figure in div.captioned-image-container; replace
      // the wrapper when the figure is all it holds.
      const wrapper = figure.parentElement
      const target = wrapper && wrapper !== doc.body && wrapper.children.length === 1 && !squash(wrapper.textContent).replace(caption, '') ? wrapper : figure
      target.replaceWith(...replacement)
    }
    return doc
  }

  let article = null
  try {
    if (typeof Readability === 'function') {
      article = new Readability(prepare(document.cloneNode(true)), { charThreshold: 300, keepClasses: false }).parse()
    }
  } catch {
    article = null
  }

  const html = article?.content && article.content.length <= MAX_HTML ? article.content : ''

  const siteName = squash(article?.siteName) || squash(meta('meta[property="og:site_name"]'))
  let title = squash(article?.title) || squash(meta('meta[property="og:title"]')) || squash(document.title) || location.hostname
  if (siteName) {
    const suffix = new RegExp(`\\s+[|\\-–—·:]\\s+${siteName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`, 'i')
    const trimmed = title.replace(suffix, '')
    if (trimmed) title = trimmed
  }
  const byline = squash(article?.byline).replace(/^by\s+/i, '')

  return {
    ok: true,
    url: pageUrl(),
    title: title.slice(0, 500),
    author: (byline.length <= 120 ? byline : '') || siteName,
    siteName,
    // Leave the excerpt empty without a real description; the server derives one from the text.
    excerpt: squash(meta('meta[name="description"]')) || squash(meta('meta[property="og:description"]')),
    publishedTime: squash(article?.publishedTime) || meta('meta[property="article:published_time"]'),
    lang: document.documentElement.lang || '',
    html,
    textLength: html ? article.length || 0 : 0,
  }
})()
