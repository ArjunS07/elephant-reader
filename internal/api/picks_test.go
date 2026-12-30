package api

import (
	"fmt"
	"net/http"
	"testing"
	"time"
)

// One-on-one picks serve two unread items from different sources, never
// repeat an item, and lift the source you keep picking.
func TestPicksLiftTheSourceYouPick(t *testing.T) {
	server, _ := newServer(t, "")
	defer server.Close()
	for _, source := range []map[string]any{
		{"id": "src_hn", "name": "Hacker News", "sourceType": "hn", "folder": "HN"},
		{"id": "src_mr", "name": "Marginal Revolution", "sourceType": "rss", "folder": "Blogs"},
	} {
		do(t, server, http.MethodPost, "/v1/sources", "", source).Body.Close()
	}
	now := time.Now().UTC().Add(-time.Hour)
	var items []map[string]any
	for i := 0; i < 8; i++ {
		for _, src := range []string{"src_hn", "src_mr"} {
			id := fmt.Sprint(src, i)
			items = append(items, map[string]any{
				"sourceId": src, "externalId": id, "canonicalUrl": "https://example.com/" + id,
				"title": "Post " + id, "excerpt": "About " + id, "publishedAt": now.Add(-time.Duration(i) * time.Minute).Format(time.RFC3339),
			})
		}
	}
	do(t, server, http.MethodPost, "/v1/ingest", "", map[string]any{"items": items}).Body.Close()

	type side struct {
		ID, Source, Excerpt string
	}
	seen := map[string]bool{}
	for i := 0; i < 6; i++ {
		var pair struct {
			A, B  side
			Count int
		}
		decode(t, do(t, server, http.MethodGet, "/v1/tune/item-pair", "", nil), &pair)
		if pair.A.Source == pair.B.Source || pair.A.Excerpt == "" || pair.Count != i {
			t.Fatalf("pair %d: %+v", i, pair)
		}
		if seen[pair.A.ID] || seen[pair.B.ID] {
			t.Fatalf("item repeated in pair %d", i)
		}
		seen[pair.A.ID], seen[pair.B.ID] = true, true
		winner, loser := pair.A.ID, pair.B.ID
		if pair.B.Source == "Marginal Revolution" {
			winner, loser = loser, winner
		}
		res := do(t, server, http.MethodPost, "/v1/tune/picks", "", map[string]any{"winner": winner, "loser": loser, "ms": 900})
		if res.StatusCode != http.StatusOK {
			t.Fatalf("pick status %d", res.StatusCode)
		}
		res.Body.Close()
	}
	var status struct {
		Picks   int
		Learned []struct {
			Source string
			Weight float64
		}
	}
	decode(t, do(t, server, http.MethodGet, "/v1/tune", "", nil), &status)
	weights := map[string]float64{}
	for _, l := range status.Learned {
		weights[l.Source] = l.Weight
	}
	if status.Picks != 6 || weights["Marginal Revolution"] < 0.25 || weights["Hacker News"] > -0.25 {
		t.Fatalf("status %+v", status)
	}
	res := do(t, server, http.MethodPost, "/v1/tune/picks", "", map[string]any{"winner": "nope", "loser": "x"})
	if res.StatusCode == http.StatusOK {
		t.Fatal("unknown items accepted")
	}
	res.Body.Close()
}
