package db

import (
	"testing"

	"elephant/internal/model"
)

func TestHighlightGroups(t *testing.T) {
	store := openTestDB(t)
	if _, err := store.InsertSource(model.Source{
		ID: "src_a", Name: "A", SourceType: "rss", Folder: "RSS", DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: true,
	}); err != nil {
		t.Fatal(err)
	}
	add := func(id, title, text string) {
		t.Helper()
		if _, err := store.InsertItem(ItemWrite{
			ID: id, SourceID: "src_a", ExternalID: id, CanonicalURL: "https://example.com/" + id,
			Title: title, Author: "x", PublishedAt: "2026-12-01T10:00:00Z", PublishedDay: "2026-12-01",
			OpenMode: "reader", ActionURL: "https://example.com/" + id, PlainText: text, Metadata: []byte(`{"kind":"generic"}`),
		}, nil); err != nil {
			t.Fatal(err)
		}
	}
	add("ports", "Why ports stay busy", "First the cranes.\n\nThen the night shift moves a third of the volume.")
	add("latency", "The latency budget", "A cache hit is a promise. Saved is not read.")
	add("gone", "Trashed", "Nothing here.")
	highlight := func(id, item, quote, note, color, at string) {
		t.Helper()
		if _, err := store.AddHighlight(model.Highlight{ID: id, ItemID: item, Quote: quote, Note: note, Color: color, CreatedAt: at}); err != nil {
			t.Fatal(err)
		}
	}
	// Made out of reading order: the night shift before the cranes.
	highlight("p2", "ports", "night  shift moves", "", "coral", "2026-12-02T00:00:00Z")
	highlight("p1", "ports", "the cranes", "walrus note", "amber", "2026-12-03T00:00:00Z")
	highlight("l1", "latency", "cache hit", "", "amber", "2026-12-04T00:00:00Z")
	highlight("g1", "gone", "Nothing", "", "amber", "2026-12-05T00:00:00Z")
	yes := true
	if _, err := store.PatchState("gone", StatePatch{Trash: &yes}); err != nil {
		t.Fatal(err)
	}

	ids := func(groups []model.HighlightGroup) (out []string) {
		for _, g := range groups {
			out = append(out, g.Item.ID+":")
			for _, h := range g.Highlights {
				out[len(out)-1] += h.ID + ","
			}
		}
		return out
	}
	check := func(name string, groups []model.HighlightGroup, err error, want ...string) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
		got := ids(groups)
		if len(got) != len(want) {
			t.Fatalf("%s: got %v, want %v", name, got, want)
		}
		for i := range want {
			if got[i] != want[i] {
				t.Fatalf("%s: got %v, want %v", name, got, want)
			}
		}
	}

	all, err := store.HighlightGroups("", nil, "", 10, 0)
	check("all", all, err, "latency:l1,", "ports:p1,p2,")
	if all[0].HighlightedAt != "2026-12-04T00:00:00Z" || all[0].Source.Name != "A" {
		t.Fatalf("group %+v", all[0])
	}

	coral, err := store.HighlightGroups("", nil, "coral", 10, 0)
	check("coral", coral, err, "ports:p2,")

	note, err := store.HighlightGroups(MatchQuery("walrus"), []string{"walrus"}, "", 10, 0)
	check("note search", note, err, "ports:p1,")

	title, err := store.HighlightGroups(MatchQuery("latency"), []string{"latency"}, "", 10, 0)
	check("title search", title, err, "latency:l1,")

	page, err := store.HighlightGroups("", nil, "", 1, 1)
	check("page", page, err, "ports:p1,p2,")
}
