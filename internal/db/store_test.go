package db

import (
	"database/sql"
	"errors"
	"fmt"
	"testing"

	"elephant/internal/model"
)

func TestCanonicalURLIsPerSource(t *testing.T) {
	store := openTestDB(t)
	if _, err := store.SQL.Exec(`CREATE UNIQUE INDEX items_canonical_url ON items(canonical_url)`); err != nil {
		t.Fatal(err)
	}
	if err := store.Migrate(); err != nil {
		t.Fatal(err)
	}
	var name string
	err := store.SQL.QueryRow(`SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'items_canonical_url'`).Scan(&name)
	if err != sql.ErrNoRows {
		t.Fatalf("global unique index: %v %q", err, name)
	}
	rows, err := store.SQL.Query(`PRAGMA index_list(items)`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	found := false
	for rows.Next() {
		var seq, unique, partial int
		var indexName, origin string
		if err := rows.Scan(&seq, &indexName, &unique, &origin, &partial); err != nil {
			t.Fatal(err)
		}
		if indexName == "items_source_canonical" {
			found = true
			if unique != 0 {
				t.Fatalf("source canonical index unique=%d", unique)
			}
		}
	}
	if !found {
		t.Fatal("missing items_source_canonical")
	}

	for _, id := range []string{"src_hn", "src_digest"} {
		if _, err := store.InsertSource(model.Source{
			ID: id, Name: id, SourceType: "rss", Folder: "RSS", DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: true,
		}); err != nil {
			t.Fatal(err)
		}
	}
	const link = "https://arxiv.org/abs/2511.18421"
	// The second source links elsewhere: one link in two sources merges
	// (see TestCrossSourceItemsMerge).
	const link2 = "https://example.com/digest/walrus"
	first, err := store.InsertItem(ItemWrite{
		ID: "item_hn", SourceID: "src_hn", ExternalID: "hn-1", CanonicalURL: link,
		Title: "HN row", Author: "alice", PublishedAt: "2026-11-26T18:00:00Z", PublishedDay: "2026-11-26",
		OpenMode: "external", ActionURL: link, PlainText: "hn walrus", Metadata: []byte(`{"kind":"hn"}`),
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	second, err := store.InsertItem(ItemWrite{
		ID: "item_digest", SourceID: "src_digest", ExternalID: "digest-1", CanonicalURL: link2,
		Title: "Digest row", Author: "bob", PublishedAt: "2026-11-26T18:00:00Z", PublishedDay: "2026-11-26",
		OpenMode: "reader", ActionURL: link2, PlainText: "digest walrus", Metadata: []byte(`{"kind":"generic"}`),
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	third, err := store.InsertItem(ItemWrite{
		ID: "item_hn_2", SourceID: "src_hn", ExternalID: "hn-2", CanonicalURL: link,
		Title: "Second episode", Author: "alice", PublishedAt: "2026-11-20T18:00:00Z", PublishedDay: "2026-11-20",
		OpenMode: "external", ActionURL: link, PlainText: "episode two", Metadata: []byte(`{"kind":"hn"}`),
	}, nil)
	if err != nil || third.ID == first.ID {
		t.Fatalf("same-source distinct guid collapsed: %+v %v", third, err)
	}

	got, err := findItemID(store.SQL, "src_hn", "hn-1", link)
	if err != nil || got != first.ID {
		t.Fatalf("external id lookup %s %v", got, err)
	}
	if _, err := findItemID(store.SQL, "src_digest", "hn-1", link); err != ErrNotFound {
		t.Fatalf("cross-source external id: %v", err)
	}
	if _, err := findItemID(store.SQL, "src_hn", "missing-guid", link); err != ErrNotFound {
		t.Fatalf("distinct guid fell back to shared url: %v", err)
	}
	byURL, err := findItemID(store.SQL, "src_digest", "", link2)
	if err != nil || byURL != second.ID {
		t.Fatalf("same-source url fallback %s %v", byURL, err)
	}
	if _, err := findItemID(store.SQL, "src_other", "", link); err != ErrNotFound {
		t.Fatalf("url fallback crossed sources: %v", err)
	}

	unread, err := store.Search(MatchQuery("walrus"), 10, 0)
	if err != nil || len(unread) != 2 {
		t.Fatalf("search all %d %v", len(unread), err)
	}
	readOnly, err := store.Read(MatchQuery("walrus"), 10, 0)
	if err != nil || len(readOnly) != 0 {
		t.Fatalf("read archive %d %v", len(readOnly), err)
	}

	yes, no := true, false
	faved, err := store.PatchState(first.ID, StatePatch{Favorite: &yes})
	if err != nil || faved.FavoritedAt == nil || faved.ReadAt != nil || faved.InLater {
		t.Fatalf("favorite %+v %v", faved, err)
	}
	if again, err := store.PatchState(first.ID, StatePatch{Favorite: &yes}); err != nil || *again.FavoritedAt != *faved.FavoritedAt {
		t.Fatalf("refavorite moved the time %+v %v", again, err)
	}
	favorites, err := store.Favorites("", 10, 0)
	if err != nil || len(favorites) != 1 || favorites[0].Item.ID != first.ID {
		t.Fatalf("favorites %+v %v", favorites, err)
	}
	if none, err := store.Favorites(MatchQuery("nomatchword"), 10, 0); err != nil || len(none) != 0 {
		t.Fatalf("favorites search %d %v", len(none), err)
	}
	if cleared, err := store.PatchState(first.ID, StatePatch{Favorite: &no}); err != nil || cleared.FavoritedAt != nil {
		t.Fatalf("unfavorite %+v %v", cleared, err)
	}

	updated, err := store.UpdateItem(first.ID, ItemWrite{
		ID: first.ID, SourceID: "src_hn", ExternalID: "hn-1", CanonicalURL: link,
		Title: "HN row revised", Author: "alice", PublishedAt: "2026-11-26T18:00:00Z", PublishedDay: "2026-11-26",
		OpenMode: "external", ActionURL: link, PlainText: "hn otter", Metadata: []byte(`{"kind":"hn"}`),
	}, nil)
	if err != nil || updated.Title != "HN row revised" {
		t.Fatalf("update %+v %v", updated, err)
	}
	hits, err := store.Search(MatchQuery("otter"), 10, 0)
	if err != nil || len(hits) != 1 || hits[0].Item.ID != first.ID {
		t.Fatalf("updated search %+v %v", hits, err)
	}
	still, err := store.Search(MatchQuery("digest"), 10, 0)
	if err != nil || len(still) != 1 || still[0].Item.ID != second.ID {
		t.Fatalf("other fts row %+v %v", still, err)
	}
	gone, err := store.Search(MatchQuery("walrus"), 10, 0)
	if err != nil || len(gone) != 1 || gone[0].Item.ID != second.ID {
		t.Fatalf("stale fts %+v %v", gone, err)
	}
}

func TestDeleteByExternalIDPrefixExcept(t *testing.T) {
	store := openTestDB(t)
	for _, id := range []string{"src_papers", "src_hn"} {
		if _, err := store.InsertSource(model.Source{
			ID: id, Name: id, SourceType: "rss", Folder: "RSS", DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: true,
		}); err != nil {
			t.Fatal(err)
		}
	}
	keepExt := "mldigest:2026-11-27:papers:finedex"
	orphanExt := "mldigest:2026-11-27:papers:2511.18421"
	otherDay := "mldigest:2026-11-26:papers:other"
	inLater := true
	insert := func(id, source, ext, title, day string, initial *model.InitialState) model.Item {
		t.Helper()
		item, err := store.InsertItem(ItemWrite{
			ID: id, SourceID: source, ExternalID: ext,
			CanonicalURL: "https://example.com/" + id, Title: title,
			PublishedAt: day + "T22:00:00Z", PublishedDay: day,
			OpenMode: "reader", ActionURL: "https://example.com/" + id,
			PlainText: title + " body", Excerpt: title,
		}, initial)
		if err != nil {
			t.Fatal(err)
		}
		return item
	}
	keep := insert("item_keep", "src_papers", keepExt, "FineDex", "2026-11-27", &model.InitialState{InLater: &inLater})
	insert("item_orphan", "src_papers", orphanExt, "FineDex old", "2026-11-27", nil)
	other := insert("item_otherday", "src_papers", otherDay, "Other day", "2026-11-26", nil)
	hn := insert("item_hn", "src_hn", "hn-99", "HN stay", "2026-11-27", nil)

	if _, err := store.DeleteByExternalIDPrefixExcept("mldigest:", []string{keepExt}); !errors.Is(err, ErrInvalidReplaceScope) {
		t.Fatalf("wide prefix: %v", err)
	}
	if _, err := store.DeleteByExternalIDPrefixExcept("mldigest:2026-11-27:%", []string{keepExt}); !errors.Is(err, ErrInvalidReplaceScope) {
		t.Fatalf("wildcard prefix: %v", err)
	}
	n, err := store.DeleteByExternalIDPrefixExcept("mldigest:2026-11-27:", []string{keepExt, keepExt, " "})
	if err != nil || n != 1 {
		t.Fatalf("deleted %d %v", n, err)
	}

	if _, _, _, _, err := store.GetItem("item_orphan"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("orphan still present: %v", err)
	}
	_, _, state, _, err := store.GetItem(keep.ID)
	if err != nil || state.InLater != true {
		t.Fatalf("kept state %+v %v", state, err)
	}
	if _, _, _, _, err := store.GetItem(other.ID); err != nil {
		t.Fatalf("other day gone: %v", err)
	}
	if _, _, _, _, err := store.GetItem(hn.ID); err != nil {
		t.Fatalf("hn gone: %v", err)
	}
	hits, err := store.Search(MatchQuery("old"), 10, 0)
	if err != nil || len(hits) != 0 {
		t.Fatalf("stale fts %+v %v", hits, err)
	}
	hits, err = store.Search(MatchQuery("FineDex"), 10, 0)
	if err != nil || len(hits) != 1 || hits[0].Item.ID != keep.ID {
		t.Fatalf("kept fts %+v %v", hits, err)
	}
}

func TestValidDigestReplacePrefix(t *testing.T) {
	ok := []string{"mldigest:2026-11-27:", "mldigest:2026-01-02:"}
	bad := []string{"", "mldigest:", "mldigest:2026-11-27", "mldigest:2026-11-27:papers:", "src_mldigest:", "mldigest:2026-13-01:", "MLDIGEST:2026-11-27:", "mldigest:2026-11-27:%"}
	for _, p := range ok {
		if !ValidDigestReplacePrefix(p) {
			t.Fatalf("rejected valid %q", p)
		}
	}
	for _, p := range bad {
		if ValidDigestReplacePrefix(p) {
			t.Fatalf("accepted invalid %q", p)
		}
	}
}

func TestCrossSourceItemsMerge(t *testing.T) {
	store := openTestDB(t)
	for _, src := range []model.Source{
		{ID: "src_hn", Name: "HN", SourceType: "hn", Folder: "HN", DefaultOpenMode: "external", DefaultQueue: "feed", Enabled: true},
		{ID: "src_blog", Name: "Blog", SourceType: "rss", Folder: "RSS", DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: true},
		{ID: "src_saved", Name: "Saved", SourceType: "manual", Folder: "Saved", DefaultOpenMode: "reader", DefaultQueue: "later", Enabled: true},
		{ID: "src_pod_a", Name: "Pod A", SourceType: "podcast", Folder: "Podcasts", DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: true},
		{ID: "src_pod_b", Name: "Pod B", SourceType: "podcast", Folder: "Podcasts", DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: true},
	} {
		if _, err := store.InsertSource(src); err != nil {
			t.Fatal(err)
		}
	}
	hnWrite := ItemWrite{
		ID: "item_hn", SourceID: "src_hn", ExternalID: "hn-9", CanonicalURL: "https://blog.example/p/post",
		Title: "A post", PublishedAt: "2026-11-26T18:00:00Z", PublishedDay: "2026-11-26", DiscussionURL: "https://news.ycombinator.com/item?id=9",
		OpenMode: "external", ActionURL: "https://blog.example/p/post", PlainText: "", Metadata: []byte(`{"kind":"hn"}`),
	}
	hn, err := store.InsertItem(hnWrite, nil)
	if err != nil {
		t.Fatal(err)
	}
	blog, err := store.InsertItem(ItemWrite{
		ID: "item_blog", SourceID: "src_blog", ExternalID: "guid-1", CanonicalURL: "http://www.blog.example/p/post/?utm_source=rss",
		Title: "A post (blog)", PublishedAt: "2026-11-26T17:00:00Z", PublishedDay: "2026-11-26",
		OpenMode: "reader", ActionURL: "https://blog.example/p/post", ContentMarkdown: "Full text about otters.", PlainText: "Full text about otters.",
		Metadata: []byte(`{}`),
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if blog.ID != hn.ID {
		t.Fatalf("blog copy became its own item %s", blog.ID)
	}
	if blog.Title != "A post" || blog.OpenMode != "reader" || blog.ContentMarkdown == "" || blog.DiscussionURL == "" {
		t.Fatalf("merged item %+v", blog)
	}
	if n := countQuery(t, store, `SELECT COUNT(*) FROM items`); n != 1 {
		t.Fatalf("%d items", n)
	}
	if hits, err := store.Search(MatchQuery("otters"), 10, 0); err != nil || len(hits) != 1 {
		t.Fatalf("merged text not indexed %d %v", len(hits), err)
	}

	// HN's next sync has no text and a new title; the text stays.
	hnWrite.Title = "A post (updated)"
	again, err := store.InsertItem(hnWrite, nil)
	if err != nil || again.ID != hn.ID || again.Title != "A post (updated)" || again.ContentMarkdown == "" || again.OpenMode != "reader" {
		t.Fatalf("update dropped merged text %+v %v", again, err)
	}

	// Saving the same link elsewhere puts the one item in Later.
	later := true
	saved, err := store.CommitIngest([]PreparedItem{{Write: ItemWrite{
		ID: "item_saved", SourceID: "src_saved", ExternalID: "https://blog.example/p/post#top", CanonicalURL: "https://blog.example/p/post#top",
		Title: "Saved", PublishedAt: "2026-11-27T10:00:00Z", PublishedDay: "2026-11-27",
		OpenMode: "reader", ActionURL: "https://blog.example/p/post", Metadata: []byte(`{}`),
	}, Initial: &model.InitialState{InLater: &later}}})
	if err != nil || saved[0].Item.ID != hn.ID || saved[0].Created {
		t.Fatalf("save %+v %v", saved, err)
	}
	if _, _, state, _, err := store.GetItem(hn.ID); err != nil || !state.InLater {
		t.Fatalf("state %+v %v", state, err)
	}

	// Podcast episodes share show URLs and never merge.
	for _, src := range []string{"src_pod_a", "src_pod_b"} {
		if _, err := store.InsertItem(ItemWrite{
			ID: "item_" + src, SourceID: src, ExternalID: "ep-1", CanonicalURL: "https://show.example/episodes",
			Title: "Episode", PublishedAt: "2026-11-26T18:00:00Z", PublishedDay: "2026-11-26",
			OpenMode: "reader", ActionURL: "https://show.example/episodes", Metadata: []byte(`{}`),
		}, nil); err != nil {
			t.Fatal(err)
		}
	}
	if n := countQuery(t, store, `SELECT COUNT(*) FROM items WHERE source_id LIKE 'src_pod_%'`); n != 2 {
		t.Fatalf("podcast episodes merged: %d", n)
	}
}

func TestMigrateMergesExistingDuplicates(t *testing.T) {
	store := openTestDB(t)
	for _, id := range []string{"src_a", "src_b"} {
		if _, err := store.InsertSource(model.Source{
			ID: id, Name: id, SourceType: "rss", Folder: "RSS", DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: true,
		}); err != nil {
			t.Fatal(err)
		}
	}
	// Rows as an older build wrote them: same link, two sources, no url_key.
	for i, row := range []struct{ id, source, url, markdown, readAt string }{
		{"item_a", "src_a", "https://example.com/story", "", ""},
		{"item_b", "src_b", "https://www.example.com/story/?utm_medium=email", "Story text", "2026-11-28T09:00:00Z"},
	} {
		if _, err := store.SQL.Exec(`
INSERT INTO items (id, source_id, external_id, canonical_url, title, published_at, published_day, open_mode, action_url, content_markdown, plain_text, created_at, updated_at)
VALUES (?, ?, ?, ?, 'Story', '2026-11-27T09:00:00Z', '2026-11-27', 'external', ?, ?, ?, ?, ?)
`, row.id, row.source, row.id, row.url, row.url, NullString(row.markdown), row.markdown, fmt.Sprintf("2026-11-27T09:0%d:00Z", i), "2026-11-27T09:00:00Z"); err != nil {
			t.Fatal(err)
		}
		if _, err := store.SQL.Exec(`INSERT INTO user_item_state (item_id, read_at, updated_at) VALUES (?, ?, '2026-11-27T09:00:00Z')`, row.id, NullString(row.readAt)); err != nil {
			t.Fatal(err)
		}
		if _, err := store.SQL.Exec(`INSERT INTO highlights (id, item_id, quote, created_at, updated_at) VALUES (?, ?, 'q', 'x', 'x')`, "hl_"+row.id, row.id); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := store.SQL.Exec(`DELETE FROM schema_migrations WHERE id = 'url_key_v1'`); err != nil {
		t.Fatal(err)
	}
	if err := store.Migrate(); err != nil {
		t.Fatal(err)
	}
	// item_b has the text, so it is kept, with item_a's highlight and both reads.
	if n := countQuery(t, store, `SELECT COUNT(*) FROM items`); n != 1 {
		t.Fatalf("%d items after merge", n)
	}
	item, _, state, highlights, err := store.GetItem("item_b")
	if err != nil || item.ContentMarkdown == "" || state.ReadAt == nil || len(highlights) != 2 {
		t.Fatalf("kept %+v %+v %d %v", item, state, len(highlights), err)
	}
	if n := countQuery(t, store, `SELECT COUNT(*) FROM items WHERE url_key IS NULL`); n != 0 {
		t.Fatalf("%d items without a url key", n)
	}
}
