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

// FromPage first extracts the readable article from a whole page, such as a
// newsletter email, dropping navigation, footers, and unsubscribe blocks.
// A page Readability can't read is converted whole.
func FromPage(src, pageURL string) (Article, error) {
	doc, err := html.Parse(strings.NewReader(src))
	if err != nil {
		return Article{}, err
	}
	page, _ := url.Parse(pageURL)
	// No CheckDocument gate: its "probably readable" test wants several
	// paragraphs over 140 characters, which short newsletters fail.
	if article, err := readability.FromDocument(doc, page); err == nil && article.Node != nil {
		if extracted, err := convert(article.Node, pageURL); err == nil && extracted.Text != "" {
			return extracted, nil
		}
	}
	// FromDocument may have changed doc; convert a fresh parse.
	return FromHTML(src, pageURL)
}

func convert(root *html.Node, baseURL string) (Article, error) {
	base, _ := url.Parse(strings.TrimSpace(baseURL))
	clean(root, base)
	markdown, err := converter.ConvertNode(root)
	if err != nil {
		return Article{}, err
	}
	return Article{Markdown: strings.TrimSpace(string(markdown)), Text: plainText(root)}, nil
}

// dropped elements carry no readable content.
var dropped = map[atom.Atom]bool{
	atom.Head: true, atom.Script: true, atom.Style: true, atom.Noscript: true, atom.Template: true,
	atom.Iframe: true, atom.Object: true, atom.Embed: true, atom.Form: true, atom.Input: true,
	atom.Button: true, atom.Select: true, atom.Textarea: true, atom.Svg: true, atom.Canvas: true,
	atom.Nav: true, atom.Source: true, atom.Video: true, atom.Audio: true,
}

func clean(n *html.Node, base *url.URL) {
	for c := n.FirstChild; c != nil; {
		next := c.NextSibling
		switch {
		case c.Type == html.CommentNode:
			n.RemoveChild(c)
		case c.Type != html.ElementNode:
		case dropped[c.DataAtom] || hidden(c) || widget(c):
			n.RemoveChild(c)
		case c.DataAtom == atom.Img:
			if !fixImage(c, base) {
				n.RemoveChild(c)
			}
		case c.DataAtom == atom.A:
			clean(c, base)
			if !fixLink(c, base) || enlargeLink(c) {
				unwrap(c)
			}
		case c.DataAtom == atom.Picture:
			promoteSources(c)
			clean(c, base)
		case c.DataAtom == atom.Table && layoutTable(c):
			clean(c, base)
			flattenTable(c)
		case c.DataAtom == atom.Figcaption:
			clean(c, base)
			italicCaption(c)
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
			clean(c, base)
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
	resolved := httpURL(src, base)
	if resolved == "" {
		return false
	}
	n.Attr = []html.Attribute{{Key: "src", Val: resolved}, {Key: "alt", Val: attr(n, "alt")}}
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
