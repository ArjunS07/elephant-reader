package ingest

import (
	"context"
	"testing"

	"elephant/internal/model"
)

func TestBareTitlesGetTitlesFromTheirText(t *testing.T) {
	for title, bare := range map[string]bool{".": true, " … ": true, "🔥🔥": true, "AI": false, "Go": false, "日本": false, "A.": true} {
		if BareTitle(title) != bare {
			t.Fatalf("BareTitle(%q) = %v", title, !bare)
		}
	}
	for text, want := range map[string]string{
		"https://good.store - Sale ends in just a few hours. Use the code SHAREGOOD25 - All profit to charity!":       "Sale ends in just a few hours.",
		"Hi. This one sentence is long enough to need cutting because it keeps on going well past eighty characters.": "This one sentence is long enough to need cutting because it keeps on going well…",
		"https://x.com": "",
	} {
		if got := TitleFromText(text); got != want {
			t.Fatalf("TitleFromText(%q) = %q, want %q", text, got, want)
		}
	}

	store := openLADB(t)
	if _, err := store.InsertSource(model.Source{
		ID: "src_yt", Name: "Hank Green", SourceType: "youtube", Folder: "Video",
		DefaultOpenMode: "external", DefaultQueue: "feed", Enabled: true,
	}); err != nil {
		t.Fatal(err)
	}
	svc := New(store)
	results, err := svc.Ingest(context.Background(), []model.IngestItem{
		{SourceID: "src_yt", ExternalID: "dot", CanonicalURL: "https://www.youtube.com/watch?v=_421jGExY_E", Title: ".",
			PlainText: "https://good.store - Sale ends in just a few hours. Use the code SHAREGOOD25 - All profit to charity!"},
		{SourceID: "src_yt", ExternalID: "empty", CanonicalURL: "https://www.youtube.com/watch?v=zzz", Title: "."},
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(results) != 2 || results[0].Item.Title != "Sale ends in just a few hours." || results[1].Item.Title != "." {
		t.Fatalf("titles %q %q", results[0].Item.Title, results[1].Item.Title)
	}

	// An item stored before this fix is repaired, and search finds it.
	if _, err := store.SQL.Exec(`UPDATE items SET title = '.' WHERE external_id = 'dot'`); err != nil {
		t.Fatal(err)
	}
	fixed, err := RepairBareTitles(store)
	if err != nil || fixed != 1 {
		t.Fatalf("repaired %d, %v", fixed, err)
	}
	var title string
	if err := store.SQL.QueryRow(`SELECT title FROM items WHERE external_id = 'dot'`).Scan(&title); err != nil || title != "Sale ends in just a few hours." {
		t.Fatalf("stored title %q %v", title, err)
	}
	var hits int
	if err := store.SQL.QueryRow(`SELECT COUNT(*) FROM items_fts WHERE items_fts MATCH 'title:sale'`).Scan(&hits); err != nil || hits != 1 {
		t.Fatalf("search hits %d %v", hits, err)
	}
}
