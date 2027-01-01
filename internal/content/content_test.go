package content

import (
	"flag"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

var update = flag.Bool("update", false, "rewrite testdata/*.md from the current converter")

// Each case is a way the regex converter this package replaced lost or
// mangled content.
func TestFromHTML(t *testing.T) {
	cases := []struct {
		name, html string
		markdown   []string // must appear in the markdown
		absent     []string // must not appear in the markdown
		text       []string // must appear in the plain text
		order      []string // must appear in the markdown in this order
	}{
		{
			name:     "attributes and uppercase tags",
			html:     `<P class="x">First para.</P><ul class="list"><li class="item">One</li><LI>Two</LI></ul><p>After.</p>`,
			markdown: []string{"First para.\n\n", "- One\n- Two", "\n\nAfter."},
			absent:   []string{"para.One", "TwoAfter"},
		},
		{
			name:     "adjacent lists stay apart without a visible marker",
			html:     `<ul><li>a</li></ul><ul><li>b</li></ul><ol><li>c</li></ol><ol><li>d</li></ol>`,
			markdown: []string{"- a", "* b", "1. c", "1) d"},
			absent:   []string{"THE END", "<!--"},
		},
		{
			name:     "superscript and subscript read as such",
			html:     `<p>E = mc<sup>2</sup>, H<sub>2</sub>O, the 5<sup>th</sup>.</p>`,
			markdown: []string{"mc²", "H₂O", "5th"},
		},
		{
			name:     "footnotes link within the page",
			html:     `<p>Claim<sup id="fnref1"><a href="#fn1">1</a></sup>.</p><ol><li id="fn1">Source. <a href="https://ex.com/posts/page#fnref1">↩</a></li></ol>`,
			markdown: []string{`[¹](#fn1 "id:fnref1")`, `[↩](#fnref1 "id:fn1")`},
			absent:   []string{"https://ex.com/posts/page#"},
		},
		{
			name:     "embeds become links",
			html:     `<p>Watch:</p><iframe src="https://www.youtube.com/embed/abc123"></iframe><iframe src="https://ad.doubleclick.net/x"></iframe>`,
			markdown: []string{"[▶ Video on YouTube](https://www.youtube.com/watch?v=abc123)"},
			absent:   []string{"doubleclick"},
		},
		{
			name:     "images keep their size and lazy source",
			html:     `<img src="data:image/gif;base64,R0" data-src="/a.png" width="800" height="450" alt="A">`,
			markdown: []string{`![A](https://ex.com/a.png "size:800x450")`},
		},
		{
			name:     "details summary reads as a lead-in",
			html:     `<details><summary>Spoiler</summary><p>Hidden.</p></details>`,
			markdown: []string{"**Spoiler**\n\nHidden."},
		},
		{
			name:     "ordered list",
			html:     `<ol><li>Step one</li><li>Step two</li></ol>`,
			markdown: []string{"1. Step one", "2. Step two"},
		},
		{
			name:     "code block keeps indentation",
			html:     "<pre><code>func main() {\n    fmt.Println(\"hi\")\n}</code></pre>",
			markdown: []string{"```", "\n    fmt.Println(\"hi\")\n"},
		},
		{
			name:     "inline formatting",
			html:     `<p>Some <strong>bold</strong>, <em>italic</em> and <code>x_y</code>.</p>`,
			markdown: []string{"**bold**", "*italic*", "`x_y`"},
			text:     []string{"Some bold, italic and x_y."},
		},
		{
			name:     "every article is kept",
			html:     `<article><p>First story.</p></article><article><p>Second story.</p></article>`,
			markdown: []string{"First story.", "Second story."},
		},
		{
			name:     "links resolve against the page",
			html:     `<p>See <a href=/docs>the docs</a>, <a href="../up">up</a>, and <a class="c" href="https://ex.com/a?b=1&amp;c=2">this</a>.</p>`,
			markdown: []string{"[the docs](https://ex.com/docs)", "[up](https://ex.com/up)", "[this](https://ex.com/a?b=1&c=2)"},
		},
		{
			name:     "unsafe links keep their text",
			html:     `<p><a href="javascript:alert(1)">Click</a> and <a href="mailto:x@y.z">mail</a>.</p>`,
			markdown: []string{"Click and mail."},
			absent:   []string{"javascript:", "mailto:", "]("},
		},
		{
			name:     "a > inside an attribute",
			html:     `<p><a href="https://ex.com" title="a > b">link</a> text</p>`,
			markdown: []string{"[link](https://ex.com)", " text"},
			absent:   []string{`b">`},
		},
		{
			name:     "images, srcset, and captions",
			html:     `<p>Look:</p><figure><img src="data:image/gif;base64,R0lGOD" srcset="/s.png 400w, /l.png 1200w" alt="Chart"><figcaption>Source: X</figcaption></figure><p>End.</p>`,
			markdown: []string{"![Chart](https://ex.com/l.png)", "Source: X", "End."},
			absent:   []string{"data:", "XEnd"},
		},
		{
			name:     "picture uses its source srcset",
			html:     `<picture><source srcset="https://cdn.ex/a,w_424.jpg 424w, https://cdn.ex/a,w_1456.jpg 1456w"><img alt="Cover"></picture>`,
			markdown: []string{"![Cover](https://cdn.ex/a,w_1456.jpg)"},
		},
		{
			name:   "tracking pixels and hidden preheaders are dropped",
			html:   `<div style="display: none">Preview text you never see</div><p>Hello.</p><img src="https://t.ex/open.gif" width="1" height="1">`,
			absent: []string{"Preview text", "open.gif"},
			text:   []string{"Hello."},
		},
		{
			name:     "layout tables become blocks",
			html:     `<section>Intro</section><table><tr><td>a</td><td>b</td></tr></table><p>Done</p>`,
			markdown: []string{"Intro\n\n", "Done"},
			absent:   []string{"Introab", "| a"},
		},
		{
			name:     "data tables stay tables",
			html:     `<table><thead><tr><th>Model</th><th>Score</th></tr></thead><tbody><tr><td>A</td><td>91</td></tr></tbody></table>`,
			markdown: []string{"| Model", "| A"},
		},
		{
			name:     "escaped html and markdown characters survive",
			html:     `<p>Use &lt;div&gt; and *stars* and snake_case_name.</p>`,
			text:     []string{"Use <div> and *stars* and snake_case_name."},
			markdown: []string{"snake"},
		},
		{
			name:     "headings start at level two",
			html:     `<h1>Title</h1><H2 id="s1">Section <em>one</em></H2><p>Body.</p><h5>Deep</h5>`,
			markdown: []string{"## Title", "## Section *one*", "\n\nBody.", "##### Deep"},
			absent:   []string{"\n# ", "oneBody"},
			text:     []string{"Title Section one Body. Deep"},
		},
		{
			name:  "a data table inside a layout table stays in place",
			html:  `<table role="presentation"><tr><td><p>Before.</p><table><thead><tr><th>A</th><th>B</th></tr></thead><tbody><tr><td>1</td><td>2</td></tr></tbody></table><p>After.</p></td></tr><tr><td><p>Footer.</p></td></tr></table>`,
			order: []string{"Before.", "| A", "| 1", "After.", "Footer."},
		},
		{
			name:   "subscribe and share widgets are dropped",
			html:   `<p>Body.</p><div class="subscription-widget-wrap"><p>Thanks for reading! Subscribe for free.</p></div><p class="button-wrapper"><a href="https://x.substack.com/subscribe">Subscribe now</a></p>`,
			absent: []string{"Subscribe"},
		},
		{
			name:     "click-to-enlarge links leave just the image",
			html:     `<a href="https://cdn.ex/big.jpg"><div class="inset"><picture><img src="https://cdn.ex/small.jpg" alt="Photo"></picture><div class="expand"><button>Expand</button></div></div></a><a href="https://ex.com/"><img src="https://ex.com/logo.png" alt="Logo"></a>`,
			markdown: []string{"![Photo](https://cdn.ex/small.jpg)", "[![Logo](https://ex.com/logo.png)](https://ex.com/)"},
			absent:   []string{"big.jpg"},
		},
		{
			name:     "bold-only headings lose the bold",
			html:     `<h4 class="header-anchor-post"><strong>A market growing</strong><div class="header-anchor-parent"><button aria-label="Link"><svg></svg></button></div></h4><h3><b>Part</b> two</h3>`,
			markdown: []string{"#### A market growing\n", "### **Part** two"},
		},
		{
			name:     "captions become italic lines",
			html:     `<figure><img src="https://ex.com/a.png" alt=""><figcaption>Source: <a href="https://bnef.com/">BNEF</a></figcaption></figure>`,
			markdown: []string{"*Source: [BNEF](https://bnef.com/)*"},
		},
		{
			name:     "blockquote paragraphs",
			html:     `<blockquote><p>Quoted one.</p><p>Quoted two.</p></blockquote>`,
			markdown: []string{"> Quoted one.", "> Quoted two."},
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := FromHTML(tc.html, "https://ex.com/posts/page")
			if err != nil {
				t.Fatal(err)
			}
			for _, want := range tc.markdown {
				if !strings.Contains(got.Markdown, want) {
					t.Errorf("markdown missing %q\n%s", want, got.Markdown)
				}
			}
			for _, bad := range tc.absent {
				if strings.Contains(got.Markdown, bad) {
					t.Errorf("markdown contains %q\n%s", bad, got.Markdown)
				}
			}
			at := 0
			for _, want := range tc.order {
				i := strings.Index(got.Markdown[at:], want)
				if i < 0 {
					t.Errorf("markdown missing %q after offset %d\n%s", want, at, got.Markdown)
					break
				}
				at += i + len(want)
			}
			for _, want := range tc.text {
				if !strings.Contains(got.Text, want) {
					t.Errorf("text missing %q\n%s", want, got.Text)
				}
			}
		})
	}
}

// TestFixtures converts whole documents in testdata and compares them with
// the reviewed markdown beside them. Files named email-*.html go through
// FromEmail and page-*.html through FromPage; the rest through FromHTML, as feed
// entries do. Run with -update after a deliberate change, then review the
// diff of testdata/*.md.
func TestFixtures(t *testing.T) {
	inputs, err := filepath.Glob("testdata/*.html")
	if err != nil || len(inputs) == 0 {
		t.Fatalf("no fixtures: %v", err)
	}
	for _, input := range inputs {
		t.Run(filepath.Base(input), func(t *testing.T) {
			raw, err := os.ReadFile(input)
			if err != nil {
				t.Fatal(err)
			}
			convert := FromHTML
			if strings.HasPrefix(filepath.Base(input), "page-") {
				convert = FromPage
			}
			if strings.HasPrefix(filepath.Base(input), "email-") {
				convert = func(src, _ string) (Article, error) { return FromEmail(src) }
			}
			got, err := convert(string(raw), "https://example.com/p/fixture")
			if err != nil {
				t.Fatal(err)
			}
			golden := strings.TrimSuffix(input, ".html") + ".md"
			if *update {
				if err := os.WriteFile(golden, []byte(got.Markdown+"\n"), 0o644); err != nil {
					t.Fatal(err)
				}
				return
			}
			want, err := os.ReadFile(golden)
			if err != nil {
				t.Fatalf("%v (run go test ./internal/content -update and review the result)", err)
			}
			if got.Markdown+"\n" != string(want) {
				t.Errorf("%s differs from %s; run with -update and review the diff\n--- got ---\n%s", input, golden, got.Markdown)
			}
		})
	}
}
