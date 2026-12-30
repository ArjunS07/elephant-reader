package api

import (
	"encoding/json"
	"fmt"
	"net/http"
	"testing"
)

func TestTuneFlow(t *testing.T) {
	server, _ := newServer(t, "")
	defer server.Close()
	for _, source := range []map[string]any{
		{"id": "src_hn", "name": "Hacker News", "sourceType": "hn", "folder": "HN"},
		{"id": "src_blog", "name": "Blog", "sourceType": "rss", "folder": "Blogs"},
		{"id": "src_pod", "name": "Show", "sourceType": "podcast", "folder": "Podcasts"},
	} {
		do(t, server, http.MethodPost, "/v1/sources", "", source).Body.Close()
	}
	var items []map[string]any
	for i := 0; i < 20; i++ {
		items = append(items, map[string]any{
			"sourceId": "src_hn", "externalId": fmt.Sprint("hn", i), "canonicalUrl": fmt.Sprintf("https://example.com/hn%d", i),
			"title": fmt.Sprintf("Story %d on topic %d", i, i%4), "publishedAt": fmt.Sprintf("2026-12-17T%02d:%02d:00Z", 8+i/2, (i%2)*30),
			"metadata": map[string]any{"kind": "hn", "points": 50 + 10*i},
		})
	}
	for i := 0; i < 10; i++ {
		src := []string{"src_blog", "src_pod"}[i%2]
		items = append(items, map[string]any{
			"sourceId": src, "externalId": fmt.Sprint("o", i), "canonicalUrl": fmt.Sprintf("https://example.com/o%d", i),
			"title": fmt.Sprintf("Essay %d", i), "publishedAt": fmt.Sprintf("2026-12-17T%02d:15:00Z", 7+i),
		})
	}
	do(t, server, http.MethodPost, "/v1/ingest", "", map[string]any{"items": items}).Body.Close()

	// Too few answers to fit.
	res := do(t, server, http.MethodPost, "/v1/tune/fit", "", nil)
	if res.StatusCode != http.StatusConflict {
		t.Fatalf("early fit %d", res.StatusCode)
	}
	res.Body.Close()

	type slate struct {
		Knobs    json.RawMessage `json:"knobs"`
		Features []float64       `json:"features"`
		Items    []struct {
			ID     string `json:"id"`
			Points *int   `json:"points"`
		} `json:"items"`
	}
	for i := 0; i < 12; i++ {
		var pair struct {
			Day  string `json:"day"`
			A, B slate
		}
		decode(t, do(t, server, http.MethodGet, "/v1/tune/pair", "", nil), &pair)
		if pair.Day != "2026-12-17" || len(pair.A.Items) != 12 || len(pair.B.Items) != 12 {
			t.Fatalf("pair %+v", pair)
		}
		ids := func(s slate) []string {
			var out []string
			for _, it := range s.Items {
				out = append(out, it.ID)
			}
			return out
		}
		// Prefer whichever slate has less HN at the top.
		choice := "same"
		if pair.A.Features[0] < pair.B.Features[0] {
			choice = "a"
		} else if pair.A.Features[0] > pair.B.Features[0] {
			choice = "b"
		}
		res := do(t, server, http.MethodPost, "/v1/tune/choices", "", map[string]any{
			"day": pair.Day, "knobsA": pair.A.Knobs, "knobsB": pair.B.Knobs, "featuresA": pair.A.Features, "featuresB": pair.B.Features,
			"itemsA": ids(pair.A), "itemsB": ids(pair.B), "choice": choice, "ms": 900,
		})
		var saved struct{ Count int }
		decode(t, res, &saved)
		if saved.Count != i+1 {
			t.Fatalf("count %d after %d answers", saved.Count, i+1)
		}
	}
	var fit struct {
		Count    int
		Knobs    map[string]float64
		Weights  map[string]float64
		FittedAt string
	}
	res = do(t, server, http.MethodPost, "/v1/tune/fit", "", nil)
	if res.StatusCode != http.StatusOK {
		t.Fatalf("fit %d", res.StatusCode)
	}
	decode(t, res, &fit)
	if fit.Count != 12 || fit.FittedAt == "" || len(fit.Weights) != 6 {
		t.Fatalf("fit %+v", fit)
	}
	// The Mixed feed still returns every item under the fitted settings.
	var feed, newest struct{ Items []json.RawMessage }
	decode(t, do(t, server, http.MethodGet, "/v1/feed?day=2026-12-17&order=mixed", "", nil), &feed)
	decode(t, do(t, server, http.MethodGet, "/v1/feed?day=2026-12-17", "", nil), &newest)
	if len(feed.Items) != len(newest.Items) || len(feed.Items) < 24 {
		t.Fatalf("mixed feed after fit has %d items, newest %d", len(feed.Items), len(newest.Items))
	}
	res = do(t, server, http.MethodDelete, "/v1/tune/settings", "", nil)
	var status struct{ FittedAt string }
	decode(t, res, &status)
	if status.FittedAt != "" {
		t.Fatal("reset kept the fitted settings")
	}
	bad := do(t, server, http.MethodPost, "/v1/tune/choices", "", map[string]any{"day": "2026-12-17", "choice": "maybe"})
	if bad.StatusCode != http.StatusBadRequest {
		t.Fatalf("bad choice %d", bad.StatusCode)
	}
	bad.Body.Close()
}
