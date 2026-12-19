package db

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"elephant/internal/model"
)

func TestUpdateItemRewritesPublishedDay(t *testing.T) {
	store := openTestDB(t)
	if _, err := store.InsertSource(model.Source{
		ID: "src_pod", Name: "Latent Space", SourceType: "podcast", Folder: "Podcasts",
		DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: true,
	}); err != nil {
		t.Fatal(err)
	}
	inserted, err := store.InsertItem(ItemWrite{
		ID: "item_ep", SourceID: "src_pod", ExternalID: "ep-2022",
		CanonicalURL: "https://example.com/ep", Title: "Libsyn episode", Author: "Show",
		PublishedAt: "2026-11-27T18:00:00Z", PublishedDay: "2026-11-27",
		OpenMode: "reader", ActionURL: "https://example.com/ep",
		PlainText: "original notes", Metadata: json.RawMessage(`{"kind":"podcast"}`),
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	updated, err := store.UpdateItem(inserted.ID, ItemWrite{
		SourceID: "src_pod", ExternalID: "ep-2022",
		CanonicalURL: "https://example.com/ep", Title: "Libsyn episode retitled", Author: "Show",
		PublishedAt: "2022-03-04T15:00:00Z", PublishedDay: "2022-03-04",
		OpenMode: "reader", ActionURL: "https://example.com/ep",
		PlainText: "corrected notes", Metadata: json.RawMessage(`{"kind":"podcast"}`),
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if updated.PublishedDay != "2022-03-04" || !strings.HasPrefix(updated.PublishedAt, "2022-03-04T15:00:00") {
		t.Fatalf("item %+v", updated)
	}
	var at, day string
	if err := store.SQL.QueryRow(`SELECT published_at, published_day FROM items WHERE id = ?`, inserted.ID).Scan(&at, &day); err != nil {
		t.Fatal(err)
	}
	if at != "2022-03-04T15:00:00Z" || day != "2022-03-04" {
		t.Fatalf("stored at=%s day=%s", at, day)
	}
	var ftsTitle, ftsPlain string
	if err := store.SQL.QueryRow(`SELECT title, plain_text FROM items_fts WHERE item_id = ?`, inserted.ID).Scan(&ftsTitle, &ftsPlain); err != nil {
		t.Fatal(err)
	}
	if ftsTitle != "Libsyn episode retitled" || ftsPlain != "corrected notes" {
		t.Fatalf("fts title=%q plain=%q", ftsTitle, ftsPlain)
	}
}

func TestMigratePurgesYouTubeShorts(t *testing.T) {
	store := openTestDB(t)
	if _, err := store.InsertSource(model.Source{
		ID: "src_yt", Name: "Channel", SourceType: "youtube", Folder: "Video",
		DefaultOpenMode: "external", DefaultQueue: "feed", Enabled: true,
	}); err != nil {
		t.Fatal(err)
	}
	meta := json.RawMessage(`{"kind":"youtube"}`)
	shortItem, err := store.InsertItem(ItemWrite{
		ID: "item_short", SourceID: "src_yt", ExternalID: "short",
		CanonicalURL: "https://www.youtube.com/shorts/aaa", Title: "A short",
		PublishedAt: "2022-03-04T15:00:00Z", PublishedDay: "2022-03-04",
		OpenMode: "external", ActionURL: "https://www.youtube.com/shorts/aaa",
		PlainText: "short text", Metadata: meta,
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := store.AddHighlight(model.Highlight{ID: "hl_short", ItemID: shortItem.ID, Quote: "clip"}); err != nil {
		t.Fatal(err)
	}
	actionShort, err := store.InsertItem(ItemWrite{
		ID: "item_action", SourceID: "src_yt", ExternalID: "action",
		CanonicalURL: "https://www.youtube.com/watch?v=action", Title: "Hidden short",
		PublishedAt: "2022-03-04T15:00:00Z", PublishedDay: "2022-03-04",
		OpenMode: "external", ActionURL: "https://m.youtube.com/Shorts/action",
		PlainText: "action text", Metadata: meta,
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	kept, err := store.InsertItem(ItemWrite{
		ID: "item_keep", SourceID: "src_yt", ExternalID: "keep",
		CanonicalURL: "https://www.youtube.com/watch?v=fff", Title: "One minute robotics demo",
		PublishedAt: "2022-03-04T15:00:00Z", PublishedDay: "2022-03-04",
		OpenMode: "external", ActionURL: "https://www.youtube.com/watch?v=fff",
		PlainText: "robotics demo", Metadata: meta,
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := store.AddHighlight(model.Highlight{ID: "hl_keep", ItemID: kept.ID, Quote: "keep me"}); err != nil {
		t.Fatal(err)
	}

	if err := store.Migrate(); err != nil {
		t.Fatal(err)
	}
	if _, _, _, _, err := store.GetItem(shortItem.ID); err != ErrNotFound {
		t.Fatalf("short item err %v", err)
	}
	if _, _, _, _, err := store.GetItem(actionShort.ID); err != ErrNotFound {
		t.Fatalf("action short err %v", err)
	}
	got, _, _, highlights, err := store.GetItem(kept.ID)
	if err != nil || got.Title != "One minute robotics demo" || len(highlights) != 1 {
		t.Fatalf("kept %+v highlights %d err %v", got, len(highlights), err)
	}
	if n := countQuery(t, store, `SELECT COUNT(*) FROM items`); n != 1 {
		t.Fatalf("items %d", n)
	}
	if n := countQuery(t, store, `SELECT COUNT(*) FROM user_item_state`); n != 1 {
		t.Fatalf("state %d", n)
	}
	if n := countQuery(t, store, `SELECT COUNT(*) FROM highlights`); n != 1 {
		t.Fatalf("highlights %d", n)
	}
	if n := countQuery(t, store, `SELECT COUNT(*) FROM items_fts`); n != 1 {
		t.Fatalf("fts %d", n)
	}
	if n := countQuery(t, store, `SELECT COUNT(*) FROM items_fts WHERE item_id = ?`, shortItem.ID); n != 0 {
		t.Fatalf("short fts %d", n)
	}
	var ftsTitle string
	if err := store.SQL.QueryRow(`SELECT title FROM items_fts WHERE item_id = ?`, kept.ID).Scan(&ftsTitle); err != nil {
		t.Fatal(err)
	}
	if ftsTitle != "One minute robotics demo" {
		t.Fatalf("fts %q", ftsTitle)
	}
	if err := store.Migrate(); err != nil {
		t.Fatal(err)
	}
	if n := countQuery(t, store, `SELECT COUNT(*) FROM items`); n != 1 {
		t.Fatalf("second migrate items %d", n)
	}
}

func TestMigrateRelaxesFontCheck(t *testing.T) {
	store := openTestDB(t)
	// Recreate the table as databases before the "bitter" font had it.
	for _, stmt := range []string{
		`DROP TABLE user_preferences`,
		`CREATE TABLE user_preferences (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  theme TEXT NOT NULL DEFAULT 'warm' CHECK (theme IN ('light', 'warm', 'dark')),
  font_family TEXT NOT NULL DEFAULT 'inter' CHECK (font_family IN ('inter', 'lora', 'newsreader')),
  font_size REAL NOT NULL DEFAULT 18,
  line_height REAL NOT NULL DEFAULT 1.65,
  column_width TEXT NOT NULL DEFAULT 'standard' CHECK (column_width IN ('cozy', 'standard', 'wide')),
  align TEXT NOT NULL DEFAULT 'left' CHECK (align IN ('left', 'center')),
  updated_at TEXT NOT NULL
)`,
		`INSERT INTO user_preferences VALUES (1, 'dark', 'lora', 19, 1.7, 'wide', 'center', '2026-11-01T00:00:00Z')`,
	} {
		if _, err := store.SQL.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := store.SQL.Exec(`UPDATE user_preferences SET font_family = 'bitter'`); err == nil {
		t.Fatal("old schema accepted bitter; the test setup is wrong")
	}
	for i := 0; i < 2; i++ {
		if err := store.Migrate(); err != nil {
			t.Fatalf("migrate %d: %v", i+1, err)
		}
	}
	prefs, err := store.GetPreferences()
	if err != nil {
		t.Fatal(err)
	}
	if prefs.Theme != "dark" || prefs.FontFamily != "lora" || prefs.FontSize != 19 || prefs.ColumnWidth != "wide" || prefs.Align != "center" {
		t.Fatalf("preferences not kept: %+v", prefs)
	}
	prefs.FontFamily = "bitter"
	prefs.Theme = "auto"
	saved, err := store.SavePreferences(prefs)
	if err != nil {
		t.Fatal(err)
	}
	if saved.FontFamily != "bitter" || saved.Theme != "auto" {
		t.Fatalf("font %q theme %q", saved.FontFamily, saved.Theme)
	}
	if n := countQuery(t, store, `SELECT COUNT(*) FROM user_preferences`); n != 1 {
		t.Fatalf("rows %d", n)
	}
}

func TestReadAndLaterStayApart(t *testing.T) {
	store := openTestDB(t)
	if _, err := store.InsertSource(model.Source{
		ID: "src_m", Name: "Chrome", SourceType: "manual", Folder: "Blogs",
		DefaultOpenMode: "reader", DefaultQueue: "later", Enabled: true,
	}); err != nil {
		t.Fatal(err)
	}
	yes := true
	readAt := "2026-12-02T00:00:00Z"
	write := ItemWrite{
		ID: "item_a", SourceID: "src_m", ExternalID: "a",
		CanonicalURL: "https://example.com/a", Title: "A",
		PublishedAt: "2026-12-01T00:00:00Z", PublishedDay: "2026-12-01",
		OpenMode: "reader", ActionURL: "https://example.com/a",
		PlainText: "a", Metadata: json.RawMessage(`{"kind":"generic"}`),
	}
	item, err := store.InsertItem(write, &model.InitialState{InLater: &yes})
	if err != nil {
		t.Fatal(err)
	}
	stateOf := func() model.UserItemState {
		t.Helper()
		_, _, state, _, err := store.GetItem(item.ID)
		if err != nil {
			t.Fatal(err)
		}
		return state
	}
	if s := stateOf(); !s.InLater || s.ReadAt != nil {
		t.Fatalf("saved: %+v", s)
	}

	// Marking read takes the item out of Later.
	if s, err := store.PatchState(item.ID, StatePatch{ReadAtSet: true, ReadAt: &readAt}); err != nil || s.InLater || s.SavedAt != nil || s.ReadAt == nil {
		t.Fatalf("mark read: %+v %v", s, err)
	}
	// Saving to Later clears read.
	if s, err := store.PatchState(item.ID, StatePatch{InLater: &yes}); err != nil || !s.InLater || s.ReadAt != nil {
		t.Fatalf("move to later: %+v %v", s, err)
	}
	// An ingest that marks read (the extension's Read now) also leaves Later.
	if _, err := store.UpdateItem(item.ID, write, &model.InitialState{ReadAt: &readAt}); err != nil {
		t.Fatal(err)
	}
	if s := stateOf(); s.InLater || s.ReadAt == nil {
		t.Fatalf("read now: %+v", s)
	}
	// A new item that arrives both saved and read is read.
	second := write
	second.ID, second.ExternalID, second.CanonicalURL = "item_b", "b", "https://example.com/b"
	both, err := store.InsertItem(second, &model.InitialState{InLater: &yes, ReadAt: &readAt})
	if err != nil {
		t.Fatal(err)
	}
	if _, _, s, _, _ := store.GetItem(both.ID); s.InLater || s.ReadAt == nil {
		t.Fatalf("new read item: %+v", s)
	}

	// Rows from before the rule that are both are settled on startup: read wins.
	if _, err := store.SQL.Exec(`UPDATE user_item_state SET in_later = 1, saved_at = ?, read_at = ? WHERE item_id = ?`, readAt, readAt, item.ID); err != nil {
		t.Fatal(err)
	}
	if err := store.Migrate(); err != nil {
		t.Fatal(err)
	}
	if s := stateOf(); s.InLater || s.SavedAt != nil || s.ReadAt == nil {
		t.Fatalf("migrated: %+v", s)
	}
}

func countQuery(t *testing.T, store *Store, query string, args ...any) int {
	t.Helper()
	var n int
	if err := store.SQL.QueryRow(query, args...).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

func openTestDB(t *testing.T) *Store {
	t.Helper()
	loc, err := time.LoadLocation("America/Los_Angeles")
	if err != nil {
		t.Fatal(err)
	}
	store, err := Open(filepath.Join(t.TempDir(), "elephant.db"), loc)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = store.Close() })
	return store
}

func TestMigrateDropsOvercastLinks(t *testing.T) {
	store := openTestDB(t)
	if _, err := store.InsertSource(model.Source{
		ID: "src_pod", Name: "Latent Space", SourceType: "podcast", Folder: "Podcasts",
		DefaultOpenMode: "deeplink", DefaultQueue: "feed", Enabled: true,
		Config: map[string]any{"overcastId": "1844", "overcastUrl": "https://overcast.fm/itunes4242", "itunesId": "4242", "keep": "yes"},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := store.InsertItem(ItemWrite{
		ID: "item_ep", SourceID: "src_pod", ExternalID: "ep",
		CanonicalURL: "https://example.com/ep", Title: "Episode", Author: "Show",
		PublishedAt: "2026-11-27T18:00:00Z", PublishedDay: "2026-11-27",
		OpenMode: "deeplink", ActionURL: "overcast://x-callback-url/add?url=x",
		PlainText: "notes", Metadata: json.RawMessage(`{"kind":"podcast","overcastUrl":"https://overcast.fm/itunes4242"}`),
	}, nil); err != nil {
		t.Fatal(err)
	}
	if err := store.dropOvercastLinks(); err != nil {
		t.Fatal(err)
	}
	var mode, action, meta string
	if err := store.SQL.QueryRow(`SELECT open_mode, action_url, metadata_json FROM items WHERE id = 'item_ep'`).Scan(&mode, &action, &meta); err != nil {
		t.Fatal(err)
	}
	if mode != "reader" || action != "https://example.com/ep" || meta != `{"kind":"podcast"}` {
		t.Fatalf("item %s %s %s", mode, action, meta)
	}
	var srcMode, config string
	if err := store.SQL.QueryRow(`SELECT default_open_mode, config_json FROM sources WHERE id = 'src_pod'`).Scan(&srcMode, &config); err != nil {
		t.Fatal(err)
	}
	if srcMode != "reader" || config != `{"keep":"yes"}` {
		t.Fatalf("source %s %s", srcMode, config)
	}
}
