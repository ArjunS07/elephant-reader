// Injected into the active tab after vendor/Readability.js. The value of the
// last expression is returned to the service worker by chrome.scripting.
//
// The output markdown targets the subset src/lib/markdown.ts renders:
// paragraphs, "## " and "### " headings, "- " lists, "> " quotes, ``` code
// fences, "![alt](url)" image lines, and inline links, **bold**, *italic*,
// and `code`. Every block except a code fence is a single line.
;(() => {
  const MAX_MARKDOWN = 400_000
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

  // ---- HTML to markdown -------------------------------------------------

  const SKIP = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'BUTTON', 'FORM', 'INPUT', 'SELECT', 'TEXTAREA', 'SVG', 'CANVAS', 'IFRAME', 'VIDEO', 'AUDIO', 'IMG', 'PICTURE', 'SOURCE', 'HR', 'NAV'])
  const BLOCK = new Set(['ADDRESS', 'ARTICLE', 'ASIDE', 'BLOCKQUOTE', 'DD', 'DETAILS', 'DIV', 'DL', 'DT', 'FIELDSET', 'FIGCAPTION', 'FIGURE', 'FOOTER', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'HEADER', 'LI', 'MAIN', 'OL', 'P', 'PRE', 'SECTION', 'SUMMARY', 'TABLE', 'TBODY', 'TD', 'TFOOT', 'TH', 'THEAD', 'TR', 'UL'])

  function wrap(text, mark) {
    const match = /^(\s*)([\s\S]*?)(\s*)$/.exec(text)
    if (!match || !match[2] || match[2].includes(mark[0])) return text
    return match[1] + mark + match[2] + mark + match[3]
  }

  function inline(node, base) {
    let out = ''
    for (const child of node.childNodes) {
      if (child.nodeType === Node.TEXT_NODE) {
        out += child.textContent.replace(/\s+/g, ' ')
        continue
      }
      if (child.nodeType !== Node.ELEMENT_NODE || SKIP.has(child.tagName)) continue
      const tag = child.tagName
      if (tag === 'BR') {
        out += ' '
      } else if (tag === 'A') {
        const label = squash(inline(child, base)).replace(/[[\]]/g, (c) => (c === '[' ? '(' : ')'))
        const href = httpUrl(child.getAttribute('href') || '', base)
        out += label && href ? `[${label}](${mdUrl(href)})` : label
      } else if (tag === 'STRONG' || tag === 'B') {
        out += wrap(inline(child, base), '**')
      } else if (tag === 'EM' || tag === 'I' || tag === 'CITE') {
        out += wrap(inline(child, base), '*')
      } else if (tag === 'CODE' || tag === 'KBD' || tag === 'SAMP') {
        const code = squash(child.textContent).replace(/`/g, "'")
        out += code ? '`' + code + '`' : ''
      } else if (BLOCK.has(tag)) {
        out += ' ' + inline(child, base) + ' '
      } else {
        out += inline(child, base)
      }
    }
    return out
  }

  // Parentheses would end a markdown URL early in the server's plain-text pass.
  const mdUrl = (url) => url.href.replace(/\(/g, '%28').replace(/\)/g, '%29')

  function largestCandidate(srcset) {
    let best = ''
    let bestWidth = -1
    // Candidates are split on ", " only: CDN URLs (Substack) contain bare commas.
    for (const candidate of String(srcset || '').split(/,\s+/)) {
      const [url, descriptor = ''] = candidate.trim().split(/\s+/)
      const width = parseFloat(descriptor) || 0
      if (url && width > bestWidth && width <= 2000) {
        best = url
        bestWidth = width
      }
    }
    return best
  }

  function imageLine(img, base) {
    const declared = (name) => parseFloat(img.getAttribute(name) || '')
    if (declared('width') < 48 || declared('height') < 48) return ''
    let src = img.getAttribute('src') || ''
    if (!src || src.startsWith('data:')) {
      src =
        largestCandidate(img.getAttribute('srcset')) ||
        largestCandidate(img.closest('picture')?.querySelector('source[srcset]')?.getAttribute('srcset'))
    }
    const url = httpUrl(src, base)
    if (!url) return ''
    const alt = squash(img.getAttribute('alt')).replace(/[[\]]/g, '')
    return `![${alt}](${mdUrl(url)})`
  }

  function pushImages(el, base, out) {
    const images = el.tagName === 'IMG' ? [el] : [...el.querySelectorAll('img')]
    for (const img of images) {
      const line = imageLine(img, base)
      if (line && out[out.length - 1] !== line) out.push(line)
    }
  }

  // A paragraph that happens to begin like block syntax would be misread.
  function guardLead(line) {
    return /^(#{1,6} |> |- |```)/.test(line) ? '​' + line : line
  }

  function listItems(list, base, out) {
    for (const li of list.children) {
      if (li.tagName !== 'LI') continue
      const nested = []
      const clone = li.cloneNode(true)
      for (const sub of clone.querySelectorAll(':scope > ul, :scope > ol')) {
        nested.push(sub)
        sub.remove()
      }
      const text = squash(inline(clone, base))
      if (text) out.push('- ' + text)
      for (const sub of nested) listItems(sub, base, out)
    }
  }

  function blocks(node, base, out) {
    let buffer = ''
    const flush = () => {
      const text = squash(buffer)
      if (text) out.push(guardLead(text))
      buffer = ''
    }
    for (const child of node.childNodes) {
      if (child.nodeType === Node.TEXT_NODE) {
        buffer += child.textContent
        continue
      }
      if (child.nodeType !== Node.ELEMENT_NODE) continue
      const tag = child.tagName
      if (tag === 'IMG' || tag === 'PICTURE') {
        flush()
        pushImages(child, base, out)
        continue
      }
      if (SKIP.has(tag)) continue
      const hasImage = tag !== 'PRE' && tag !== 'TABLE' && !!child.querySelector('img')
      // Image wrappers (Substack's a.image-link, <p><img></p>, figure divs)
      // carry no text of their own; walk into them so the image survives.
      if (hasImage && !squash(child.textContent)) {
        flush()
        blocks(child, base, out)
        continue
      }
      if (!BLOCK.has(tag)) {
        buffer += tag === 'BR' ? ' ' : inline({ childNodes: [child] }, base)
        if (hasImage) {
          flush()
          pushImages(child, base, out)
        }
        continue
      }
      flush()
      if (/^H[1-6]$/.test(tag)) {
        // Headings are bold already; drop the bold some editors wrap them in.
        const text = squash(inline(child, base).replace(/\*\*/g, ''))
        if (text) out.push((tag === 'H1' || tag === 'H2' ? '## ' : '### ') + text)
      } else if (tag === 'P' || tag === 'DT' || tag === 'DD' || tag === 'SUMMARY') {
        const text = squash(inline(child, base))
        if (text) out.push(guardLead(text))
        if (hasImage) pushImages(child, base, out)
      } else if (tag === 'FIGCAPTION') {
        const text = squash(inline(child, base))
        if (text) out.push(wrap(text, '*'))
      } else if (tag === 'UL' || tag === 'OL') {
        const items = []
        listItems(child, base, items)
        if (items.length) out.push(items.join('\n'))
      } else if (tag === 'PRE') {
        const code = child.textContent.replace(/\r\n/g, '\n').replace(/^\n+|\s+$/g, '').replace(/^```/gm, "'''")
        if (code) out.push('```\n' + code + '\n```')
      } else if (tag === 'BLOCKQUOTE') {
        const inner = []
        blocks(child, base, inner)
        const text = squash(inner.join(' ').replace(/^(## |### |- |> )/gm, ''))
        if (text) out.push('> ' + text)
      } else if (tag === 'TABLE') {
        const rows = []
        for (const row of child.querySelectorAll('tr')) {
          const cells = [...row.children].map((cell) => squash(inline(cell, base))).filter(Boolean)
          if (cells.length) rows.push('- ' + cells.join(' · '))
        }
        if (rows.length) out.push(rows.join('\n'))
      } else {
        blocks(child, base, out)
      }
    }
    flush()
  }

  function htmlToMarkdown(html, base) {
    const doc = new DOMParser().parseFromString(html, 'text/html')
    const out = []
    blocks(doc.body, base, out)
    let markdown = out.join('\n\n')
    if (markdown.length > MAX_MARKDOWN) {
      const cut = markdown.lastIndexOf('\n\n', MAX_MARKDOWN)
      markdown = markdown.slice(0, cut > 0 ? cut : MAX_MARKDOWN)
    }
    return markdown
  }

  // ---- extract ----------------------------------------------------------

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

  let markdown = ''
  try {
    markdown = article?.content ? htmlToMarkdown(article.content, location.href) : ''
  } catch {
    markdown = ''
  }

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
    markdown,
  }
})()
