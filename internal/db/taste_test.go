package db

import (
	"math"
	"testing"
	"time"
)

func TestEngagementWeighsActionsAndDecays(t *testing.T) {
	store := openTestDB(t)
	addSource(t, store, "src_a", "rss")
	addSource(t, store, "src_b", "rss")
	now := time.Now().UTC()
	today := now.Format("2006-01-02")
	for _, id := range []string{"a_fav", "a_later", "a_read", "a_none", "a_trash"} {
		addItem(t, store, id, "src_a", today, 1, 0)
	}
	addItem(t, store, "b_none", "src_b", today, 1, 0)
	for id, patch := range map[string]StatePatch{
		"a_fav":   {Favorite: ptr(true)},
		"a_later": {InLater: ptr(true)},
		"a_read":  {ReadAtSet: true, ReadAt: ptr(now.Format(time.RFC3339))},
		"a_trash": {Trash: ptr(true)},
	} {
		if _, err := store.PatchState(id, patch); err != nil {
			t.Fatal(err)
		}
	}
	got, err := store.Engagement(now)
	if err != nil {
		t.Fatal(err)
	}
	a, b := got["src_a"], got["src_b"]
	if math.Abs(a.Shown-5) > 0.15 || math.Abs(a.Engaged-(weightFavorite+weightLater+weightRead)) > 0.15 {
		t.Fatalf("src_a %+v", a)
	}
	if b.Engaged != 0 || math.Abs(b.Shown-1) > 0.05 {
		t.Fatalf("src_b %+v", b)
	}
	// A month later the same history counts half.
	later, err := store.Engagement(now.Add(tasteHalfLife))
	if err != nil {
		t.Fatal(err)
	}
	if r := later["src_a"].Engaged / a.Engaged; math.Abs(r-0.5) > 0.05 {
		t.Fatalf("decay ratio %v", r)
	}

	items, err := store.TasteItems(10)
	if err != nil {
		t.Fatal(err)
	}
	ids := map[string]bool{}
	for _, item := range items {
		ids[item.ID] = true
	}
	// A quick read without progress is too weak a signal for topics.
	if !ids["a_fav"] || !ids["a_later"] || ids["a_none"] || ids["a_trash"] || ids["b_none"] {
		t.Fatalf("taste items %v", ids)
	}
}
