package api

import (
	"fmt"
	"net/http"
	"testing"

	"elephant/internal/model"
)

func TestFeedMixedOrder(t *testing.T) {
	server, _ := newServer(t, "")
	defer server.Close()
	for _, source := range []map[string]any{
		{"id": "src_hn", "name": "Hacker News", "sourceType": "hn", "folder": "HN"},
		{"id": "src_blog", "name": "Blog", "sourceType": "rss", "folder": "Blogs"},
	} {
		do(t, server, http.MethodPost, "/v1/sources", "", source).Body.Close()
	}
	// Eight HN stories from 14:00 to 21:00, then two older blog posts.
	var items []map[string]any
	for i := 0; i < 8; i++ {
		items = append(items, map[string]any{
			"sourceId": "src_hn", "externalId": fmt.Sprint("hn", i), "canonicalUrl": fmt.Sprintf("https://example.com/hn%d", i),
			"title": fmt.Sprintf("Story %d about topic %d", i, i), "publishedAt": fmt.Sprintf("2026-12-17T%02d:00:00Z", 14+i),
			"metadata": map[string]any{"kind": "hn", "points": 100 + i},
		})
	}
	for i := 0; i < 2; i++ {
		items = append(items, map[string]any{
			"sourceId": "src_blog", "externalId": fmt.Sprint("b", i), "canonicalUrl": fmt.Sprintf("https://example.com/b%d", i),
			"title": fmt.Sprintf("Essay %d on housing", i), "publishedAt": fmt.Sprintf("2026-12-17T%02d:00:00Z", 11+i),
		})
	}
	res := do(t, server, http.MethodPost, "/v1/ingest", "", map[string]any{"items": items})
	if res.StatusCode != http.StatusOK {
		t.Fatalf("ingest %d", res.StatusCode)
	}
	res.Body.Close()

	sourcesOf := func(feed model.Feed) []string {
		out := make([]string, len(feed.Items))
		for i, row := range feed.Items {
			out[i] = row.Source.ID
		}
		return out
	}
	var newest, mixed model.Feed
	decode(t, do(t, server, http.MethodGet, "/v1/feed?day=2026-12-17", "", nil), &newest)
	decode(t, do(t, server, http.MethodGet, "/v1/feed?day=2026-12-17&order=mixed", "", nil), &mixed)
	if len(newest.Items) != 10 || len(mixed.Items) != 10 {
		t.Fatalf("items newest %d mixed %d", len(newest.Items), len(mixed.Items))
	}
	if got := sourcesOf(newest); got[0] != "src_hn" || got[7] != "src_hn" || got[8] != "src_blog" {
		t.Fatalf("newest order changed: %v", got)
	}
	got := sourcesOf(mixed)
	firstBlog := -1
	for i, src := range got {
		if src == "src_blog" {
			firstBlog = i
			break
		}
	}
	if firstBlog < 0 || firstBlog > 3 {
		t.Fatalf("mixed should bring a blog post into the first four: %v", got)
	}
	// One source stays newest first even when mixed is asked for.
	var single model.Feed
	decode(t, do(t, server, http.MethodGet, "/v1/feed?day=2026-12-17&order=mixed&sourceId=src_hn", "", nil), &single)
	for i := 1; i < len(single.Items); i++ {
		if single.Items[i].Item.PublishedAt > single.Items[i-1].Item.PublishedAt {
			t.Fatalf("single-source feed not newest first")
		}
	}
	bad := do(t, server, http.MethodGet, "/v1/feed?order=random", "", nil)
	if bad.StatusCode != http.StatusBadRequest {
		t.Fatalf("bad order %d", bad.StatusCode)
	}
	bad.Body.Close()
}
