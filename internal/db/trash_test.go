package db

import (
	"testing"

	"elephant/internal/model"
)

func TestTrashHidesItemEverywhere(t *testing.T) {
	store := openTestDB(t)
	if _, err := store.InsertSource(model.Source{
		ID: "src_a", Name: "A", SourceType: "rss", Folder: "RSS", DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: true,
	}); err != nil {
		t.Fatal(err)
	}
	item, err := store.InsertItem(ItemWrite{
		ID: "item_t", SourceID: "src_a", ExternalID: "t-1", CanonicalURL: "https://example.com/t",
		Title: "Trash me", Author: "x", PublishedAt: "2026-12-01T10:00:00Z", PublishedDay: "2026-12-01",
		OpenMode: "reader", ActionURL: "https://example.com/t", PlainText: "pangolin", Metadata: []byte(`{"kind":"generic"}`),
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	yes, no := true, false
	now := "2026-12-02T00:00:00Z"
	if _, err := store.PatchState(item.ID, StatePatch{InLater: &yes, Favorite: &yes, ReadAtSet: true, ReadAt: &now}); err != nil {
		t.Fatal(err)
	}
	if _, err := store.PatchState(item.ID, StatePatch{InLater: &yes}); err != nil {
		t.Fatal(err)
	}
	state, err := store.PatchState(item.ID, StatePatch{Trash: &yes})
	if err != nil || state.TrashedAt == nil || !state.InLater {
		t.Fatalf("trash %+v %v", state, err)
	}
	visible := func() map[string]int {
		counts, _ := store.Counts("", "")
		day, _ := store.DayItems("2026-12-01", "", "")
		later, _ := store.Later()
		search, _ := store.Search(MatchQuery("pangolin"), 10, 0)
		read, _ := store.Read("", 10, 0)
		favs, _ := store.Favorites("", 10, 0)
		trash, _ := store.Trash("", 10, 0)
		return map[string]int{"counts": counts["2026-12-01"], "day": len(day), "later": len(later), "search": len(search),
			"read": len(read), "favorites": len(favs), "trash": len(trash)}
	}
	got := visible()
	for k, v := range got {
		if (k == "trash") != (v == 1) {
			t.Fatalf("trashed item visibility %v", got)
		}
	}
	if _, _, st, _, err := store.GetItem(item.ID); err != nil || st.TrashedAt == nil {
		t.Fatalf("item still opens by id: %+v %v", st, err)
	}
	restored, err := store.PatchState(item.ID, StatePatch{Trash: &no})
	if err != nil || restored.TrashedAt != nil || restored.FavoritedAt == nil || !restored.InLater {
		t.Fatalf("restore %+v %v", restored, err)
	}
	if got := visible(); got["day"] != 1 || got["trash"] != 0 || got["favorites"] != 1 || got["later"] != 1 {
		t.Fatalf("after restore %v", got)
	}
	// Saving to Later restores a trashed item.
	if _, err := store.PatchState(item.ID, StatePatch{Trash: &yes}); err != nil {
		t.Fatal(err)
	}
	saved, err := store.PatchState(item.ID, StatePatch{InLater: &yes})
	if err != nil || saved.TrashedAt != nil || !saved.InLater {
		t.Fatalf("save restores %+v %v", saved, err)
	}
}
