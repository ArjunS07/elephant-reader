package db

import (
	"testing"
	"time"
)

func TestPickCandidatesSkipEmptyTitles(t *testing.T) {
	store := openTestDB(t)
	addSource(t, store, "src_a", "youtube")
	today := time.Now().UTC().Format("2006-01-02")
	addItem(t, store, "good", "src_a", today, 1, 0)
	addItem(t, store, "dot", "src_a", today, 1, 0)
	if _, err := store.SQL.Exec(`UPDATE items SET title = ? WHERE id = 'dot'`, " . "); err != nil {
		t.Fatal(err)
	}
	got, err := store.PickCandidates(time.Now().Add(-48 * time.Hour))
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 1 || got[0].ID != "good" {
		t.Fatalf("candidates %+v", got)
	}
	for title, want := range map[string]bool{".": false, "—": false, "Go 1.24": true, "日本語": true, "AI": false} {
		if pickable(title) != want {
			t.Fatalf("pickable(%q) = %v", title, !want)
		}
	}
}
