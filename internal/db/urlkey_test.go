package db

import "testing"

func TestURLKey(t *testing.T) {
	same := [][]string{
		{"https://example.com/post/one", "http://www.example.com/post/one/", "https://EXAMPLE.com/post/one#comments", "https://example.com/post/one?utm_source=rss&utm_medium=feed"},
		{"https://www.youtube.com/watch?v=abc123", "https://youtu.be/abc123?si=xyz", "https://m.youtube.com/watch?v=abc123&t=10s&feature=share"},
		{"https://arxiv.org/abs/2401.01234", "https://arxiv.org/abs/2401.01234v3", "http://arxiv.org/pdf/2401.01234v2.pdf", "https://arxiv.org/pdf/2401.01234"},
		{"https://author.substack.com/p/a-post", "https://author.substack.com/p/a-post?r=2xyz&utm_campaign=post&triedRedirect=true"},
		{"https://example.com/read?id=7&page=2", "https://example.com/read?page=2&id=7&fbclid=abc"},
	}
	for _, group := range same {
		want := URLKey(group[0])
		if want == "" {
			t.Fatalf("empty key for %q", group[0])
		}
		for _, raw := range group[1:] {
			if got := URLKey(raw); got != want {
				t.Errorf("URLKey(%q) = %q, want %q", raw, got, want)
			}
		}
	}

	different := [][2]string{
		{"https://example.com/read?id=7", "https://example.com/read?id=8"},
		{"https://example.com/a", "https://example.org/a"},
		{"https://example.com/r?r=1", "https://example.com/r?r=2"},
	}
	for _, pair := range different {
		if URLKey(pair[0]) == URLKey(pair[1]) {
			t.Errorf("%q and %q share a key", pair[0], pair[1])
		}
	}

	for _, raw := range []string{"", "https://example.com", "https://example.com/", "https://example.com/?utm_source=x", "overcast://open", "mailto:a@b.c"} {
		if got := URLKey(raw); got != "" {
			t.Errorf("URLKey(%q) = %q, want none", raw, got)
		}
	}
}
