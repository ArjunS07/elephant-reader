package api

import (
	"fmt"
	"net/http"
	"testing"
	"time"

	"elephant/internal/db"
	"elephant/internal/model"
)

// Favouriting and saving one source's items lifts that source and items on
// the same topic in the Mixed feed; a "less" mark lowers a source.
func TestMixedLearnsFromReadLaterFavorites(t *testing.T) {
	server, store := newServer(t, "")
	defer server.Close()
	for _, source := range []map[string]any{
		{"id": "src_hn", "name": "Hacker News", "sourceType": "hn", "folder": "HN"},
		{"id": "src_mr", "name": "Marginal Revolution", "sourceType": "rss", "folder": "Blogs"},
		{"id": "src_pod", "name": "Show", "sourceType": "podcast", "folder": "Podcasts"},
	} {
		do(t, server, http.MethodPost, "/v1/sources", "", source).Body.Close()
	}
	now := time.Now().UTC()
	day := now.Add(-2 * time.Hour)
	past := now.Add(-5 * 24 * time.Hour)
	var items []map[string]any
	add := func(src, id, title string, at time.Time) {
		items = append(items, map[string]any{
			"sourceId": src, "externalId": id, "canonicalUrl": "https://example.com/" + id,
			"title": title, "publishedAt": at.Format(time.RFC3339),
		})
	}
	// History: you favourite and save economics posts from MR and ignore HN.
	for i := 0; i < 6; i++ {
		add("src_mr", fmt.Sprint("mr-old", i), fmt.Sprintf("Inflation, tariffs and the economics of housing supply %d", i), past.Add(time.Duration(i)*time.Minute))
		add("src_hn", fmt.Sprint("hn-old", i), fmt.Sprintf("Kubernetes operators and container runtime internals %d", i), past.Add(time.Duration(i)*time.Minute))
	}
	// Today: newest are HN and a podcast, oldest is an MR economics post.
	for i := 0; i < 20; i++ {
		add("src_hn", fmt.Sprint("hn", i), fmt.Sprintf("Kubernetes scheduler internals part %d", i), day.Add(-time.Duration(i)*time.Minute))
		add("src_pod", fmt.Sprint("pod", i), fmt.Sprintf("Podcast episode about gardening %d", i), day.Add(-time.Duration(30+i)*time.Minute))
	}
	add("src_mr", "mr-today", "Housing supply, tariffs and inflation economics", day.Add(-3*time.Hour))
	do(t, server, http.MethodPost, "/v1/ingest", "", map[string]any{"items": items}).Body.Close()

	for i := 0; i < 6; i++ {
		id := itemID(t, store, "src_mr", fmt.Sprint("mr-old", i))
		if _, err := store.PatchState(id, db.StatePatch{Favorite: ptr(true)}); err != nil {
			t.Fatal(err)
		}
	}
	dayKey := day.In(store.Loc).Format("2006-01-02")
	position := func() int {
		var feed model.Feed
		decode(t, do(t, server, http.MethodGet, "/v1/feed?order=mixed&day="+dayKey, "", nil), &feed)
		for i, row := range feed.Items {
			if row.Item.ExternalID == "mr-today" {
				return i
			}
		}
		t.Fatal("mr-today missing")
		return -1
	}
	liked := position()
	if liked > 2 {
		t.Fatalf("favourited source's post is at %d, want in the top 3", liked)
	}

	// Marking MR "less" pushes it back down. Marks apply at once.
	do(t, server, http.MethodPatch, "/v1/sources/src_mr", "", map[string]any{"config": map[string]any{"rank": "less"}}).Body.Close()
	if got := position(); got <= liked {
		t.Fatalf("after marking less the post is at %d, was %d", got, liked)
	}
	var status struct {
		Learned []struct {
			Source     string
			Weight     float64
			Preference string
		}
	}
	decode(t, do(t, server, http.MethodGet, "/v1/tune", "", nil), &status)
	found := false
	for _, l := range status.Learned {
		if l.Source == "Marginal Revolution" && l.Preference == "less" {
			found = true
		}
	}
	if !found {
		t.Fatalf("learned summary %+v", status.Learned)
	}
}

func itemID(t *testing.T, store *db.Store, src, external string) string {
	t.Helper()
	var id string
	if err := store.SQL.QueryRow(`SELECT id FROM items WHERE source_id = ? AND external_id = ?`, src, external).Scan(&id); err != nil {
		t.Fatal(err)
	}
	return id
}

func ptr[T any](v T) *T { return &v }
