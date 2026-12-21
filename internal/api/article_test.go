package api

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"elephant/internal/model"
)

// A Hacker News story opens in the reader: its first open fetches the linked
// page's article. A page with no article opens on the web from then on.
func TestHNStoryFetchesArticleOnOpen(t *testing.T) {
	paragraph := strings.Repeat("Write-ahead logging lets readers keep reading while one writer appends to the log. ", 6)
	fetches := 0
	page := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fetches++
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		if r.URL.Path == "/empty" {
			fmt.Fprint(w, `<html><head><title>Sign in</title></head><body><nav>Home</nav><p>Sign in.</p></body></html>`)
			return
		}
		fmt.Fprintf(w, `<html><head><title>WAL</title></head><body><nav><a href="/">Home</a></nav>
<article><h1>WAL</h1><p>%s</p><p>%s</p><p>%s</p></article><footer>© Blog</footer></body></html>`, paragraph, paragraph, paragraph)
	}))
	defer page.Close()

	server, _ := newServer(t, "")
	defer server.Close()
	res := do(t, server, http.MethodPost, "/v1/sources", "", map[string]any{"id": "src_hn", "name": "HN", "sourceType": "hn", "folder": "HN", "defaultOpenMode": "reader"})
	res.Body.Close()
	meta := map[string]any{"kind": "hn", "points": 120, "commentCount": 10}
	items := []map[string]any{
		{"sourceId": "src_hn", "externalId": "1", "canonicalUrl": page.URL + "/wal", "discussionUrl": "https://news.ycombinator.com/item?id=1", "title": "WAL", "plainText": "WAL", "metadata": meta},
		{"sourceId": "src_hn", "externalId": "2", "canonicalUrl": page.URL + "/empty", "discussionUrl": "https://news.ycombinator.com/item?id=2", "title": "Login wall", "plainText": "Login wall", "metadata": meta},
	}
	var ingested struct {
		Items []model.Item `json:"items"`
	}
	decode(t, do(t, server, http.MethodPost, "/v1/ingest", "", map[string]any{"items": items}), &ingested)
	if len(ingested.Items) != 2 || ingested.Items[0].OpenMode != "reader" {
		t.Fatalf("ingested %+v", ingested.Items)
	}

	open := func(id string) model.Item {
		var detail struct {
			Item model.Item `json:"item"`
		}
		decode(t, do(t, server, http.MethodGet, "/v1/items/"+id, "", nil), &detail)
		return detail.Item
	}
	story := open(ingested.Items[0].ID)
	if story.OpenMode != "reader" || !strings.Contains(story.ContentMarkdown, "Write-ahead logging") || strings.Contains(story.ContentMarkdown, "Home") {
		t.Fatalf("story %q %q", story.OpenMode, story.ContentMarkdown)
	}
	if story.DiscussionURL != "https://news.ycombinator.com/item?id=1" {
		t.Fatalf("discussion %q", story.DiscussionURL)
	}
	// The article is stored: opening again fetches nothing.
	open(ingested.Items[0].ID)
	if fetches != 1 {
		t.Fatalf("fetches %d", fetches)
	}

	wall := open(ingested.Items[1].ID)
	if wall.OpenMode != "external" || wall.ContentMarkdown != "" {
		t.Fatalf("wall %q %q", wall.OpenMode, wall.ContentMarkdown)
	}
}
