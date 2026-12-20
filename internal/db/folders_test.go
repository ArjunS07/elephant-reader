package db

import (
	"errors"
	"fmt"
	"slices"
	"testing"

	"elephant/internal/model"
)

func seedFolderFixture(t *testing.T, store *Store) {
	t.Helper()
	sources := []model.Source{
		{ID: "src_hn", Name: "HN", SourceType: "hn", Folder: "HN", DefaultOpenMode: "external", DefaultQueue: "feed", Enabled: true},
		{ID: "src_blog", Name: "Blog", SourceType: "rss", Folder: "RSS", DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: true},
		{ID: "src_chrome", Name: "Chrome", SourceType: "manual", Folder: "Later", DefaultOpenMode: "reader", DefaultQueue: "later", Enabled: true},
		{ID: "src_off", Name: "Paused", SourceType: "rss", Folder: "RSS", DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: false},
	}
	for _, src := range sources {
		if _, err := store.InsertSource(src); err != nil {
			t.Fatal(err)
		}
	}
	days := []string{"2026-12-16", "2026-12-17"}
	for i, src := range sources {
		for j, day := range days {
			link := fmt.Sprintf("https://example.com/%s/%d", src.ID, j)
			if _, err := store.InsertItem(ItemWrite{
				ID: fmt.Sprintf("item_%d_%d", i, j), SourceID: src.ID, ExternalID: link, CanonicalURL: link,
				Title: "Item", PublishedAt: day + "T12:00:00Z", PublishedDay: day,
				OpenMode: "reader", ActionURL: link, ContentMarkdown: "Full **article** text", PlainText: "Full article text",
				Metadata: []byte(`{"kind":"generic"}`),
			}, nil); err != nil {
				t.Fatal(err)
			}
		}
	}
}

func itemIDs(rows []model.ItemRow) []string {
	ids := make([]string, len(rows))
	for i, row := range rows {
		ids[i] = row.Item.ID
	}
	return ids
}

// Inbox starts as exactly the old "All" feed: same days, same counts, same
// rows in the same order, paused sources still hidden.
func TestInboxMatchesAll(t *testing.T) {
	store := openTestDB(t)
	seedFolderFixture(t, store)

	all, err := store.Counts("All", "")
	if err != nil {
		t.Fatal(err)
	}
	inbox, err := store.Counts(InboxID, "")
	if err != nil {
		t.Fatal(err)
	}
	if fmt.Sprint(all) != fmt.Sprint(inbox) || all["2026-12-17"] != 3 {
		t.Fatalf("counts: all %v inbox %v", all, inbox)
	}
	for _, day := range []string{"2026-12-16", "2026-12-17"} {
		allRows, err := store.DayItems(day, "All", "")
		if err != nil {
			t.Fatal(err)
		}
		inboxRows, err := store.DayItems(day, InboxID, "")
		if err != nil {
			t.Fatal(err)
		}
		if !slices.Equal(itemIDs(allRows), itemIDs(inboxRows)) {
			t.Fatalf("%s: all %v inbox %v", day, itemIDs(allRows), itemIDs(inboxRows))
		}
	}
	// A source filter still narrows a folder view.
	rows, err := store.DayItems("2026-12-17", InboxID, "src_hn")
	if err != nil || len(rows) != 1 || rows[0].Source.ID != "src_hn" {
		t.Fatalf("source filter: %v %v", err, itemIDs(rows))
	}
}

func TestFolderListAndUnknownFolder(t *testing.T) {
	store := openTestDB(t)
	folders, err := store.ListFolders()
	if err != nil {
		t.Fatal(err)
	}
	if len(folders) != 1 || folders[0].ID != InboxID || !folders[0].IsInbox || folders[0].Name != "Inbox" {
		t.Fatalf("folders: %+v", folders)
	}
	if got := countQuery(t, store, `SELECT COUNT(*) FROM folder_rules WHERE folder_id = ? AND match = 'type' AND cap_count IS NULL`, InboxID); got != len(model.SourceTypes) {
		t.Fatalf("inbox rules: %d", got)
	}
	if _, err := store.DayItems("2026-12-17", "fld_missing", ""); !errors.Is(err, ErrNotFound) {
		t.Fatalf("unknown folder: %v", err)
	}
}

// Lists leave out the article body; the reader's single-item read keeps it.
func TestListRowsOmitArticleBody(t *testing.T) {
	store := openTestDB(t)
	seedFolderFixture(t, store)
	rows, err := store.DayItems("2026-12-17", InboxID, "")
	if err != nil || len(rows) == 0 {
		t.Fatalf("rows: %v %d", err, len(rows))
	}
	for _, row := range rows {
		if row.Item.ContentMarkdown != "" || row.Item.PlainText != "" {
			t.Fatalf("list row carries body: %+v", row.Item)
		}
	}
	item, _, _, _, err := store.GetItem(rows[0].Item.ID)
	if err != nil || item.ContentMarkdown == "" || item.PlainText == "" {
		t.Fatalf("get item: %v %+v", err, item)
	}
}

// Existing libraries are backfilled once, pinned, when the migration first runs.
func TestMigrateBackfillsFolders(t *testing.T) {
	store := openTestDB(t)
	seedFolderFixture(t, store)
	for _, stmt := range []string{
		`DELETE FROM item_folders`,
		`DELETE FROM folder_rules`,
		`DELETE FROM folders`,
		`DELETE FROM schema_migrations WHERE id = 'folders_v1'`,
	} {
		if _, err := store.SQL.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}
	if err := store.Migrate(); err != nil {
		t.Fatal(err)
	}
	if got := countQuery(t, store, `SELECT COUNT(*) FROM item_folders WHERE folder_id = ? AND pinned_at IS NOT NULL`, InboxID); got != 8 {
		t.Fatalf("backfilled %d, want 8", got)
	}
	// Running it again changes nothing.
	if err := store.Migrate(); err != nil {
		t.Fatal(err)
	}
	if got := countQuery(t, store, `SELECT COUNT(*) FROM item_folders`); got != 8 {
		t.Fatalf("after rerun %d", got)
	}
}

// A source rule overrides its type rule, and a cap of 0 keeps the source out.
func TestSourceRuleOverridesTypeRule(t *testing.T) {
	store := openTestDB(t)
	if _, err := store.SQL.Exec(`
INSERT INTO folder_rules (id, folder_id, match, match_value, cap_count, cap_period, created_at, updated_at)
VALUES ('rule_x', ?, 'source', 'src_hn', 0, 'day', 'now', 'now')`, InboxID); err != nil {
		t.Fatal(err)
	}
	seedFolderFixture(t, store)
	if got := countQuery(t, store, `
SELECT COUNT(*) FROM item_folders f JOIN items i ON i.id = f.item_id
WHERE f.folder_id = ? AND i.source_id = 'src_hn'`, InboxID); got != 0 {
		t.Fatalf("excluded source admitted %d", got)
	}
	if got := countQuery(t, store, `
SELECT COUNT(*) FROM item_folders f JOIN items i ON i.id = f.item_id
WHERE f.folder_id = ? AND i.source_id = 'src_blog'`, InboxID); got != 2 {
		t.Fatalf("type rule admitted %d", got)
	}
}

// When an update moves an item to another day, its folder rows follow.
func TestFolderDayFollowsItem(t *testing.T) {
	store := openTestDB(t)
	seedFolderFixture(t, store)
	item, _, _, _, err := store.GetItem("item_1_0")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := store.UpdateItem(item.ID, ItemWrite{
		SourceID: item.SourceID, ExternalID: item.ExternalID, CanonicalURL: item.CanonicalURL,
		Title: "Moved", PublishedAt: "2026-12-18T09:00:00Z", PublishedDay: "2026-12-18",
		OpenMode: item.OpenMode, ActionURL: item.ActionURL, ContentMarkdown: "Full **article** text", PlainText: "Full article text",
		Metadata: []byte(`{"kind":"generic"}`),
	}, nil); err != nil {
		t.Fatal(err)
	}
	counts, err := store.Counts(InboxID, "")
	if err != nil {
		t.Fatal(err)
	}
	if counts["2026-12-18"] != 1 || counts["2026-12-16"] != 2 {
		t.Fatalf("counts after move: %v", counts)
	}
	if got := countQuery(t, store, `SELECT COUNT(*) FROM item_folders WHERE item_id = ? AND published_day = '2026-12-18'`, item.ID); got != 1 {
		t.Fatalf("folder day not updated: %d", got)
	}
}

// ML Digest joins Papers, every source's folder field names its format, and
// the folders become formats only: topic folders are deleted and each format
// with sources gets a folder holding its items.
func TestMigrateSourcesByFormat(t *testing.T) {
	store := openTestDB(t)
	seedFolderFixture(t, store)
	for _, stmt := range []string{
		`UPDATE sources SET folder = 'AI' WHERE id = 'src_blog'`,
		`UPDATE sources SET folder = 'ML Digest' WHERE id = 'src_off'`,
		`INSERT INTO folders (id, name, position, is_inbox, created_at, updated_at) VALUES ('fld_ai', 'AI', 1, 0, '', '')`,
		`INSERT INTO folder_rules (id, folder_id, match, match_value, created_at, updated_at) VALUES ('rule_ai', 'fld_ai', 'source', 'src_blog', '', '')`,
		`INSERT INTO folders (id, name, position, is_inbox, created_at, updated_at) VALUES ('fld_rss', 'rss', 2, 0, '', '')`,
		`DELETE FROM schema_migrations WHERE id IN ('sources_by_format_v1', 'folders_by_format_v1')`,
	} {
		if _, err := store.SQL.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}
	if err := store.Migrate(); err != nil {
		t.Fatal(err)
	}
	blog, _ := store.GetSource("src_blog")
	digest, _ := store.GetSource("src_off")
	chrome, _ := store.GetSource("src_chrome")
	if blog.Folder != "RSS" || digest.SourceType != "papers" || digest.Folder != "Papers" || chrome.Folder != "Saved" {
		t.Fatalf("blog %q, digest %q %q, chrome %q", blog.Folder, digest.SourceType, digest.Folder, chrome.Folder)
	}
	folders, err := store.ListFolders()
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, f := range folders {
		names = append(names, f.Name)
	}
	if !slices.Equal(names, []string{"Inbox", "rss", "Papers", "HN"}) {
		t.Fatalf("folders %v", names)
	}
	// The existing "rss" folder is reused and holds the enabled RSS items.
	if got := countQuery(t, store, `SELECT COUNT(*) FROM item_folders WHERE folder_id = 'fld_rss'`); got != 2 {
		t.Fatalf("%d items in RSS", got)
	}
	if got := countQuery(t, store, `SELECT COUNT(*) FROM folder_rules WHERE folder_id = 'fld_ai'`); got != 0 {
		t.Fatalf("%d AI rules left", got)
	}
}
