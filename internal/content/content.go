// Package content turns article HTML into the markdown elephant stores.
//
// content_markdown is CommonMark with GFM tables and strikethrough. The
// reader renders it with markdown-it with raw HTML disabled
// (src/lib/markdown.ts), so anything not expressible in markdown is dropped
// here rather than passed through. Every producer converts through this
// package: feed entries, newsletter email, the Chrome extension, and imports.
//
// Content headings start at level 2, because the reader shows the item title
// as the page's h1. Links and images are absolute http(s) URLs; anything else
// is unwrapped (links) or removed (images).
package content

import (
	"net/url"
	"path"
	"strconv"
	"strings"

	readability "codeberg.org/readeck/go-readability/v2"
	htmltomarkdown "github.com/JohannesKaufmann/html-to-markdown/v2/converter"
	"github.com/JohannesKaufmann/html-to-markdown/v2/plugin/base"
	"github.com/JohannesKaufmann/html-to-markdown/v2/plugin/commonmark"
	"github.com/JohannesKaufmann/html-to-markdown/v2/plugin/strikethrough"
	"github.com/JohannesKaufmann/html-to-markdown/v2/plugin/table"
	"golang.org/x/net/html"
	"golang.org/x/net/html/atom"
)

// Article is converted content: markdown for the reader and plain text for
// search and excerpts.
type Article struct {
	Markdown string
	Text     string
}

var converter = htmltomarkdown.NewConverter(
	htmltomarkdown.WithPlugins(
		base.NewBasePlugin(),
		commonmark.NewCommonmarkPlugin(
			commonmark.WithStrongDelimiter("**"),
			commonmark.WithEmDelimiter("*"),
			commonmark.WithBulletListMarker("-"),
		),
		table.NewTablePlugin(),
		strikethrough.NewStrikethroughPlugin(),
	),
)

// FromHTML converts an HTML fragment or document. baseURL is the page the
// HTML came from; relative links and images resolve against it.
func FromHTML(src, baseURL string) (Article, error) {
	doc, err := html.Parse(strings.NewReader(src))
	if err != nil {
		return Article{}, err
	}
	return convert(doc, baseURL)
}

// FromPage first extracts the readable article from a whole web page,
// dropping navigation and footers.
// A page Readability can't read is converted whole.
func FromPage(src, pageURL string) (Article, error) {
	doc, err := html.Parse(strings.NewReader(src))
	if err != nil {
		return Article{}, err
	}
	page, _ := url.Parse(pageURL)
	// No CheckDocument gate: its "probably readable" test wants several
	// paragraphs over 140 characters, which short articles fail.
	if article, err := readability.FromDocument(doc, page); err == nil && article.Node != nil {
		if extracted, err := convert(article.Node, pageURL); err == nil && extracted.Text != "" {
			return extracted, nil
		}
	}
	// FromDocument may have changed doc; convert a fresh parse.
	return FromHTML(src, pageURL)
}

// FromEmail converts a whole newsletter email. An email has no navigation to
// cut away, and guessing at its main block, as FromPage does, can drop a short
// letter's only link. Only its housekeeping goes: the lines that offer the web
// copy, the mailing preferences, and a way to unsubscribe.
func FromEmail(src string) (Article, error) {
	doc, err := html.Parse(strings.NewReader(src))
	if err != nil {
		return Article{}, err
	}
	var links []*html.Node
	walk(doc, func(n *html.Node) {
		if n.DataAtom == atom.A && housekeeping(n) {
			links = append(links, n)
		}
	})
	for _, link := range links {
		line := housekeepingLine(link)
		if line.Parent != nil {
			line.Parent.RemoveChild(line)
		}
	}
	return convert(doc, "")
}

// housekeeping reports a link about the mailing rather than in the letter.
func housekeeping(a *html.Node) bool {
	return linkSays(a, browserPhrases) || linkSays(a, mailingPhrases)
}

// housekeepingLine is the block around a housekeeping link when nothing else
// is in it, so its sentence goes too; otherwise just the link.
func housekeepingLine(link *html.Node) *html.Node {
	line := link.Parent
	for line != nil && !(block[line.DataAtom] && line.DataAtom != atom.Br) {
		line = line.Parent
	}
	if line == nil || len(plainText(line)) > 400 {
		return link
	}
	alone := true
	walk(line, func(n *html.Node) {
		if n.DataAtom == atom.A && !housekeeping(n) || heading[n.DataAtom] {
			alone = false
		}
	})
	if !alone {
		return link
	}
	return line
}

func convert(root *html.Node, baseURL string) (Article, error) {
	base, _ := url.Parse(strings.TrimSpace(baseURL))
	x := &cleaner{base: base, targets: map[string]bool{}}
	walk(root, func(n *html.Node) {
		if n.DataAtom == atom.A {
			if id := x.fragment(attr(n, "href")); id != "" {
				x.targets[id] = true
			}
		}
	})
	x.clean(root)
	markdown, err := converter.ConvertNode(root)
	if err != nil {
		return Article{}, err
	}
	return Article{Markdown: tidy(string(markdown)), Text: plainText(root)}, nil
}

// cleaner carries what clean needs across the tree: the page's URL, and the
// ids that in-page links (footnotes, back references) point at.
type cleaner struct {
	base    *url.URL
	targets map[string]bool
}

// endMarker is what html-to-markdown writes between two adjacent lists so
// they stay separate. The reader renders raw HTML as text, so it would show.
var endMarker = "<!--THE END-->"

// tidy replaces converter markers. A list right after another list gets the
// other bullet ("*" for "-", ")" for ".") instead, which CommonMark also reads
// as a new list.
func tidy(markdown string) string {
	lines := strings.Split(markdown, "\n")
	out := lines[:0]
	alter, previous := false, false
	for _, line := range lines {
		switch {
		case strings.TrimSpace(line) == endMarker:
			alter = !previous
			continue
		case line == "" || strings.HasPrefix(line, " ") || strings.HasPrefix(line, "\t"):
		case strings.HasPrefix(line, "- "):
			if alter {
				line = "* " + line[2:]
			}
		case orderedItem(line) > 0:
			if alter {
				i := orderedItem(line)
				line = line[:i] + ")" + line[i+1:]
			}
		default:
			alter = false
		}
		previous = alter
		out = append(out, line)
	}
	joined := strings.Join(out, "\n")
	for strings.Contains(joined, "\n\n\n") {
		joined = strings.ReplaceAll(joined, "\n\n\n", "\n\n")
	}
	return strings.TrimSpace(joined)
}

// orderedItem returns the index of the "." after an ordered list number at
// the start of line, or 0.
func orderedItem(line string) int {
	i := 0
	for i < len(line) && i < 9 && line[i] >= '0' && line[i] <= '9' {
		i++
	}
	if i > 0 && i+1 < len(line) && line[i] == '.' && line[i+1] == ' ' {
		return i
	}
	return 0
}

// fragment returns the id an href points at when it links within the page
// itself: "#fn1", or the page's own URL with a fragment.
func (x *cleaner) fragment(raw string) string {
	raw = strings.TrimSpace(raw)
	if strings.HasPrefix(raw, "#") {
		return strings.TrimPrefix(raw, "#")
	}
	if x.base == nil {
		return ""
	}
	ref, err := url.Parse(raw)
	if err != nil || ref.Fragment == "" {
		return ""
	}
	abs := x.base.ResolveReference(ref)
	if abs.Host == x.base.Host && abs.Path == x.base.Path && abs.RawQuery == x.base.RawQuery {
		return abs.Fragment
	}
	return ""
}

// dropped elements carry no readable content.
var dropped = map[atom.Atom]bool{
	atom.Head: true, atom.Script: true, atom.Style: true, atom.Noscript: true, atom.Template: true,
	atom.Form: true, atom.Input: true,
	atom.Button: true, atom.Select: true, atom.Textarea: true, atom.Svg: true, atom.Canvas: true,
	atom.Nav: true, atom.Source: true,
}

// embedded elements can't play in the reader. Each becomes a link.
var embedded = map[atom.Atom]bool{
	atom.Iframe: true, atom.Object: true, atom.Embed: true, atom.Video: true, atom.Audio: true,
}

// embedLink returns a paragraph linking to an embed's media, or nil when it
// has no usable URL (ad frames, tracking iframes).
func embedLink(n *html.Node, base *url.URL) *html.Node {
	src := attr(n, "src")
	if src == "" {
		src = attr(n, "data")
	}
	if src == "" {
		walk(n, func(c *html.Node) {
			if src == "" && c.DataAtom == atom.Source {
				src = attr(c, "src")
			}
		})
	}
	src = httpURL(src, base)
	if src == "" {
		return nil
	}
	u, _ := url.Parse(src)
	host := strings.TrimPrefix(strings.ToLower(u.Host), "www.")
	label := "Embedded content"
	switch {
	case strings.HasSuffix(host, "youtube.com") || strings.HasSuffix(host, "youtube-nocookie.com"):
		if strings.HasPrefix(u.Path, "/embed/") {
			id := strings.Trim(strings.TrimPrefix(u.Path, "/embed/"), "/")
			if id == "" || strings.Contains(id, "/") {
				return nil
			}
			src = "https://www.youtube.com/watch?v=" + url.QueryEscape(id)
		}
		label = "Video on YouTube"
	case strings.HasSuffix(host, "vimeo.com"):
		if id := strings.Trim(strings.TrimPrefix(u.Path, "/video/"), "/"); strings.HasPrefix(u.Path, "/video/") && id != "" {
			src = "https://vimeo.com/" + id
		}
		label = "Video on Vimeo"
	case n.DataAtom == atom.Video:
		label = "Video"
	case n.DataAtom == atom.Audio:
		label = "Audio"
	case strings.HasSuffix(host, "twitter.com") || strings.HasSuffix(host, "x.com"):
		label = "Post on X"
	case strings.Contains(host, "spotify.com"):
		label = "Listen on Spotify"
	case strings.Contains(host, "doubleclick") || strings.Contains(host, "googletagmanager") || strings.Contains(host, "facebook.com"):
		return nil
	default:
		label = "Embedded content from " + host
	}
	if title := strings.TrimSpace(attr(n, "title")); title != "" && len(title) < 120 && n.DataAtom == atom.Iframe {
		label += ": " + title
	}
	a := &html.Node{Type: html.ElementNode, Data: "a", DataAtom: atom.A, Attr: []html.Attribute{{Key: "href", Val: src}}}
	a.AppendChild(&html.Node{Type: html.TextNode, Data: "▶ " + label})
	p := &html.Node{Type: html.ElementNode, Data: "p", DataAtom: atom.P}
	p.AppendChild(a)
	return p
}

// fragmentLink keeps a footnote or back-reference link inside the page. The
// link's title carries the id of where it sits ("id:fnref1"), so the reader
// can jump back to it: markdown has no other place for an id.
func (x *cleaner) fragmentLink(a *html.Node, target string) {
	own := attr(a, "id")
	if own == "" {
		for p, depth := a.Parent, 0; p != nil && depth < 3 && own == ""; p, depth = p.Parent, depth+1 {
			if id := attr(p, "id"); id != "" && (x.targets[id] || p.DataAtom == atom.Sup || p.DataAtom == atom.Span) {
				own = id
			}
		}
	}
	a.Attr = []html.Attribute{{Key: "href", Val: "#" + target}}
	if own != "" {
		a.Attr = append(a.Attr, html.Attribute{Key: "title", Val: "id:" + own})
	}
}

// markTarget gives an element that an in-page link points at an anchor: the
// first in-page link inside it, usually the footnote's back reference,
// carries its id.
func (x *cleaner) markTarget(n *html.Node) {
	id := attr(n, "id")
	if id == "" || !x.targets[id] {
		return
	}
	done := false
	walk(n, func(c *html.Node) {
		if done || c.DataAtom != atom.A || !strings.HasPrefix(attr(c, "href"), "#") {
			return
		}
		done = true
		for i, a := range c.Attr {
			if a.Key == "title" {
				c.Attr[i].Val = "id:" + id
				return
			}
		}
		c.Attr = append(c.Attr, html.Attribute{Key: "title", Val: "id:" + id})
	})
}

var superscripts = map[rune]rune{
	'0': '⁰', '1': '¹', '2': '²', '3': '³', '4': '⁴', '5': '⁵', '6': '⁶', '7': '⁷', '8': '⁸', '9': '⁹',
	'+': '⁺', '-': '⁻', '=': '⁼', '(': '⁽', ')': '⁾', 'n': 'ⁿ', 'i': 'ⁱ',
}

var subscripts = map[rune]rune{
	'0': '₀', '1': '₁', '2': '₂', '3': '₃', '4': '₄', '5': '₅', '6': '₆', '7': '₇', '8': '₈', '9': '₉',
	'+': '₊', '-': '₋', '=': '₌', '(': '₍', ')': '₎',
}

// script rewrites a <sup> or <sub>'s text in Unicode superscript or subscript
// characters, so "mc<sup>2</sup>" reads "mc²" and not "mc2". Text with a
// character that has no such form, like "[1]" or "th", is left as it is.
func script(n *html.Node, sup bool) {
	table := subscripts
	if sup {
		table = superscripts
	}
	var texts []*html.Node
	var visit func(*html.Node)
	visit = func(c *html.Node) {
		if c.Type == html.TextNode {
			texts = append(texts, c)
		}
		for k := c.FirstChild; k != nil; k = k.NextSibling {
			visit(k)
		}
	}
	visit(n)
	for _, t := range texts {
		for _, r := range strings.TrimSpace(t.Data) {
			if _, ok := table[r]; !ok {
				return
			}
		}
	}
	for _, t := range texts {
		t.Data = strings.Map(func(r rune) rune {
			if mapped, ok := table[r]; ok {
				return mapped
			}
			return r
		}, strings.TrimSpace(t.Data))
	}
}

func (x *cleaner) clean(n *html.Node) {
	base := x.base
	for c := n.FirstChild; c != nil; {
		next := c.NextSibling
		switch {
		case c.Type == html.CommentNode:
			n.RemoveChild(c)
		case c.Type != html.ElementNode:
		case hidden(c) || widget(c):
			n.RemoveChild(c)
		case embedded[c.DataAtom]:
			// A video or embed becomes a link to it, so "the video above"
			// still points somewhere.
			if link := embedLink(c, base); link != nil {
				n.InsertBefore(link, c)
			}
			n.RemoveChild(c)
		case dropped[c.DataAtom]:
			n.RemoveChild(c)
		case c.DataAtom == atom.Img:
			if !fixImage(c, base) {
				n.RemoveChild(c)
			}
		case c.DataAtom == atom.A:
			x.clean(c)
			if id := x.fragment(attr(c, "href")); id != "" && plainText(c) != "" {
				x.fragmentLink(c, id)
			} else if !fixLink(c, base) || enlargeLink(c) {
				unwrap(c)
			}
		case c.DataAtom == atom.Picture:
			promoteSources(c)
			x.clean(c)
		case c.DataAtom == atom.Table && layoutTable(c):
			x.clean(c)
			flattenTable(c)
		case c.DataAtom == atom.Figcaption:
			x.clean(c)
			italicCaption(c)
		case c.DataAtom == atom.Sup || c.DataAtom == atom.Sub:
			x.clean(c)
			script(c, c.DataAtom == atom.Sup)
			x.markTarget(c)
			unwrap(c)
		case c.DataAtom == atom.Summary:
			// <details> can't stay collapsed in markdown; its summary reads
			// as a bold lead-in instead of running into the hidden text.
			x.clean(c)
			strong := &html.Node{Type: html.ElementNode, Data: "strong", DataAtom: atom.Strong}
			for k := c.FirstChild; k != nil; k = c.FirstChild {
				c.RemoveChild(k)
				strong.AppendChild(k)
			}
			c.AppendChild(strong)
			c.Data, c.DataAtom, c.Attr = "p", atom.P, nil
		default:
			switch c.DataAtom {
			case atom.H1:
				c.Data, c.DataAtom = "h2", atom.H2
			case atom.Td, atom.Th:
				// Readability can return a cell without its table.
				if nearestTable(c) == nil {
					c.Data, c.DataAtom = "div", atom.Div
				}
			}
			x.clean(c)
			x.markTarget(c)
			if heading[c.DataAtom] {
				if only := onlyChild(c); only != nil && (only.DataAtom == atom.Strong || only.DataAtom == atom.B) {
					unwrap(only) // headings are bold already
				}
			}
		}
		c = next
	}
}

// widgetClasses mark subscribe boxes, share bars, and buttons that Substack
// and newsletter platforms put inside the article body.
var widgetClasses = []string{"subscription-widget", "subscribe-widget", "button-wrapper", "captioned-button-wrap", "share-dialog", "post-ufi"}

func widget(n *html.Node) bool {
	class := attr(n, "class")
	for _, name := range widgetClasses {
		if strings.Contains(class, name) {
			return true
		}
	}
	return false
}

var heading = map[atom.Atom]bool{atom.H1: true, atom.H2: true, atom.H3: true, atom.H4: true, atom.H5: true, atom.H6: true}

// onlyChild returns n's single element child when n has no other content.
// Empty elements, such as wrappers left after clean removed a button, don't
// count.
func onlyChild(n *html.Node) *html.Node {
	var only *html.Node
	for c := n.FirstChild; c != nil; c = c.NextSibling {
		switch {
		case c.Type == html.TextNode && strings.TrimSpace(c.Data) == "":
		case c.Type == html.ElementNode && empty(c):
		case c.Type == html.ElementNode && only == nil:
			only = c
		default:
			return nil
		}
	}
	return only
}

// empty reports an element with no text and no image inside.
func empty(n *html.Node) bool {
	if n.DataAtom == atom.Img || strings.TrimSpace(plainText(n)) != "" {
		return false
	}
	found := false
	walk(n, func(c *html.Node) { found = found || c.DataAtom == atom.Img })
	return !found
}

// enlargeLink reports a link that wraps one image and no text, and points at
// an image file: the "click to enlarge" pattern. The image alone is kept.
func enlargeLink(a *html.Node) bool {
	var img *html.Node
	images := 0
	walk(a, func(c *html.Node) {
		if c.DataAtom == atom.Img {
			img = c
			images++
		}
	})
	if images != 1 || plainText(a) != "" {
		return false
	}
	href := attr(a, "href")
	if href == attr(img, "src") || strings.Contains(href, "substackcdn.com/image/") {
		return true
	}
	u, err := url.Parse(href)
	if err != nil {
		return false
	}
	switch strings.ToLower(path.Ext(u.Path)) {
	case ".jpg", ".jpeg", ".png", ".gif", ".webp", ".avif":
		return true
	}
	return false
}

// italicCaption turns a figcaption into an italic paragraph, which the
// reader styles as the caption of the image above it.
func italicCaption(caption *html.Node) {
	for c := caption.FirstChild; c != nil; c = c.NextSibling {
		if c.Type == html.ElementNode && block[c.DataAtom] {
			caption.Data, caption.DataAtom = "div", atom.Div
			return
		}
	}
	em := &html.Node{Type: html.ElementNode, Data: "em", DataAtom: atom.Em}
	for c := caption.FirstChild; c != nil; c = caption.FirstChild {
		caption.RemoveChild(c)
		em.AppendChild(c)
	}
	caption.AppendChild(em)
	caption.Data, caption.DataAtom, caption.Attr = "p", atom.P, nil
}

// hidden reports elements a reader never sees, such as newsletter preheader
// text.
func hidden(n *html.Node) bool {
	if hasAttr(n, "hidden") || attr(n, "aria-hidden") == "true" {
		return true
	}
	style := strings.ToLower(strings.ReplaceAll(attr(n, "style"), " ", ""))
	return strings.Contains(style, "display:none") || strings.Contains(style, "visibility:hidden")
}

// fixImage resolves the image's URL, choosing the largest srcset candidate
// when src is missing or a data: placeholder. It reports false for tracking
// pixels and images without a usable URL.
func fixImage(n *html.Node, base *url.URL) bool {
	for _, name := range []string{"width", "height"} {
		if v, err := strconv.ParseFloat(strings.TrimSuffix(attr(n, name), "px"), 64); err == nil && v <= 2 {
			return false
		}
	}
	src := strings.TrimSpace(attr(n, "src"))
	if src == "" || strings.HasPrefix(src, "data:") {
		src = largestCandidate(attr(n, "srcset"))
	}
	// Lazy-loading scripts keep the real image in a data- attribute until it
	// scrolls into view, which never happens for a saved page.
	for _, lazy := range []string{"data-src", "data-lazy-src", "data-original"} {
		if v := strings.TrimSpace(attr(n, lazy)); v != "" && (src == "" || strings.HasPrefix(src, "data:")) {
			src = v
		}
	}
	if src == "" || strings.HasPrefix(src, "data:") {
		src = largestCandidate(attr(n, "data-srcset"))
	}
	resolved := httpURL(src, base)
	if resolved == "" {
		return false
	}
	// The title carries the image's size ("size:800x600") so the reader can
	// reserve its space before it loads and the text below doesn't jump.
	w, werr := strconv.Atoi(strings.TrimSuffix(strings.TrimSpace(attr(n, "width")), "px"))
	h, herr := strconv.Atoi(strings.TrimSuffix(strings.TrimSpace(attr(n, "height")), "px"))
	n.Attr = []html.Attribute{{Key: "src", Val: resolved}, {Key: "alt", Val: attr(n, "alt")}}
	if werr == nil && herr == nil && w > 2 && h > 2 {
		n.Attr = append(n.Attr, html.Attribute{Key: "title", Val: "size:" + strconv.Itoa(w) + "x" + strconv.Itoa(h)})
	}
	return true
}

// promoteSources gives a <picture>'s <img> the first <source> srcset when the
// img has none, before clean drops the <source> elements.
func promoteSources(picture *html.Node) {
	var img *html.Node
	srcset := ""
	walk(picture, func(n *html.Node) {
		switch {
		case n.DataAtom == atom.Img && img == nil:
			img = n
		case n.DataAtom == atom.Source && srcset == "":
			srcset = attr(n, "srcset")
		}
	})
	if img != nil && srcset != "" && attr(img, "srcset") == "" {
		img.Attr = append(img.Attr, html.Attribute{Key: "srcset", Val: srcset})
	}
}

func fixLink(n *html.Node, base *url.URL) bool {
	href := httpURL(attr(n, "href"), base)
	if href == "" {
		return false
	}
	n.Attr = []html.Attribute{{Key: "href", Val: href}}
	return true
}

// largestCandidate picks the widest URL in a srcset. Candidates are split on
// ", " only, because CDN URLs (Substack's among them) contain bare commas.
func largestCandidate(srcset string) string {
	best, bestWidth := "", -1.0
	for _, candidate := range strings.Split(srcset, ", ") {
		fields := strings.Fields(candidate)
		if len(fields) == 0 {
			continue
		}
		width := 0.0
		if len(fields) > 1 {
			width, _ = strconv.ParseFloat(strings.TrimRight(fields[1], "wx"), 64)
		}
		if width > bestWidth {
			best, bestWidth = fields[0], width
		}
	}
	return best
}

func httpURL(raw string, base *url.URL) string {
	ref, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || raw == "" {
		return ""
	}
	if base != nil {
		ref = base.ResolveReference(ref)
	}
	if (ref.Scheme != "http" && ref.Scheme != "https") || ref.Host == "" {
		return ""
	}
	return ref.String()
}

// layoutTable follows Readability's data-table test: a table with a caption,
// header cells, or a header group holds data; a presentation table, one with
// nested tables, or a single row or column is layout, as newsletter emails
// use them.
func layoutTable(t *html.Node) bool {
	if attr(t, "role") == "presentation" {
		return true
	}
	rows, cols, data, nested := 0, 0, false, false
	walk(t, func(n *html.Node) {
		switch n.DataAtom {
		case atom.Caption, atom.Th, atom.Thead:
			data = true
		case atom.Table:
			if n != t {
				nested = true
			}
		case atom.Tr:
			rows++
			cells := 0
			for c := n.FirstChild; c != nil; c = c.NextSibling {
				if c.DataAtom == atom.Td || c.DataAtom == atom.Th {
					cells++
				}
			}
			cols = max(cols, cells)
		}
	})
	if data {
		return false
	}
	return nested || rows <= 1 || cols <= 1 || rows*cols < 10
}

// flattenTable replaces a layout table with its own cells, each as a block.
// Cells are chosen before anything moves: a nested table's cells belong to
// that table and stay in it.
func flattenTable(t *html.Node) {
	var cells []*html.Node
	walk(t, func(n *html.Node) {
		if (n.DataAtom == atom.Td || n.DataAtom == atom.Th) && nearestTable(n) == t {
			cells = append(cells, n)
		}
	})
	for _, cell := range cells {
		cell.Parent.RemoveChild(cell)
		cell.Data, cell.DataAtom, cell.Attr = "div", atom.Div, nil
		t.Parent.InsertBefore(cell, t)
	}
	t.Parent.RemoveChild(t)
}

func nearestTable(n *html.Node) *html.Node {
	for p := n.Parent; p != nil; p = p.Parent {
		if p.DataAtom == atom.Table {
			return p
		}
	}
	return nil
}

func unwrap(n *html.Node) {
	for c := n.FirstChild; c != nil; c = n.FirstChild {
		n.RemoveChild(c)
		n.Parent.InsertBefore(c, n)
	}
	n.Parent.RemoveChild(n)
}

// block elements end a line in the plain text.
var block = map[atom.Atom]bool{
	atom.P: true, atom.Div: true, atom.Li: true, atom.Br: true, atom.Tr: true, atom.Td: true, atom.Th: true,
	atom.H1: true, atom.H2: true, atom.H3: true, atom.H4: true, atom.H5: true, atom.H6: true,
	atom.Blockquote: true, atom.Pre: true, atom.Figcaption: true, atom.Section: true, atom.Article: true,
}

// plainText is the visible text with blocks separated by spaces, for the
// search index and excerpts.
func plainText(root *html.Node) string {
	var b strings.Builder
	var visit func(*html.Node)
	visit = func(n *html.Node) {
		if n.Type == html.TextNode {
			b.WriteString(n.Data)
			return
		}
		for c := n.FirstChild; c != nil; c = c.NextSibling {
			visit(c)
		}
		if n.Type == html.ElementNode && block[n.DataAtom] {
			b.WriteByte(' ')
		}
	}
	visit(root)
	return strings.Join(strings.Fields(b.String()), " ")
}

func walk(n *html.Node, fn func(*html.Node)) {
	for c := n.FirstChild; c != nil; c = c.NextSibling {
		if c.Type == html.ElementNode {
			fn(c)
		}
		walk(c, fn)
	}
}

func attr(n *html.Node, key string) string {
	for _, a := range n.Attr {
		if a.Key == key {
			return a.Val
		}
	}
	return ""
}

func hasAttr(n *html.Node, key string) bool {
	for _, a := range n.Attr {
		if a.Key == key {
			return true
		}
	}
	return false
}

// browserPhrases are how newsletters label the web copy of an email.
var browserPhrases = []string{
	"view in browser", "view in your browser", "view this email in your browser", "view it in your browser",
	"view online", "read online", "view on the web", "read on the web", "view this post on the web",
	"open in browser", "web version", "view as a web page", "view as webpage",
}

// mailingPhrases label the links that manage a subscription.
var mailingPhrases = []string{
	"unsubscribe", "opt out", "email preferences", "manage preferences", "update your preferences",
	"manage your subscription", "manage subscription", "preferences",
}

// linkSays reports whether a link's text is, give or take a few words, one of
// the phrases. A long link that merely mentions one is part of the letter.
func linkSays(a *html.Node, phrases []string) bool {
	text := strings.ToLower(strings.Join(strings.Fields(plainText(a)), " "))
	for _, phrase := range phrases {
		if strings.Contains(text, phrase) && len(text) <= len(phrase)+20 {
			return true
		}
	}
	return false
}

// BrowserLink returns the "view in browser" link of a newsletter email, so
// "Open original" has somewhere real to go, or "" when there is none.
func BrowserLink(src string) string {
	doc, err := html.Parse(strings.NewReader(src))
	if err != nil {
		return ""
	}
	found := ""
	walk(doc, func(n *html.Node) {
		if found != "" || n.DataAtom != atom.A {
			return
		}
		if linkSays(n, browserPhrases) {
			found = httpURL(attr(n, "href"), nil)
		}
	})
	return found
}
