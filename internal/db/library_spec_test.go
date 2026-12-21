package db

import (
	"bytes"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"testing"

	"elephant/internal/model"
	"elephant/internal/shelf"
)

var updateSpec = flag.Bool("update", false, "rewrite spec/library.json from the database")

// The shared table the web app and ElephantKit test their shelf models
// against. See docs/library-model.md.
type librarySpec struct {
	Lists  map[shelf.ListID]specList `json:"lists"`
	States []specState               `json:"states"`
}

type specList struct {
	SortKey string          `json:"sortKey"`
	Fixed   map[string]bool `json:"fixed"`
}

type specState struct {
	State     shelf.State                  `json:"state"`
	Lists     []shelf.ListID               `json:"lists"`
	Available []shelf.Action               `json:"available"`
	Apply     map[shelf.Action]shelf.State `json:"apply"`
}

const specDay = "2026-12-01"

func specItem(t *testing.T, store *Store, id string) {
	t.Helper()
	if _, err := store.InsertItem(ItemWrite{
		ID: id, SourceID: "src_spec", ExternalID: id, CanonicalURL: "https://example.com/" + id,
		Title: "Spec " + id, Author: "x", PublishedAt: specDay + "T10:00:00Z", PublishedDay: specDay,
		OpenMode: "reader", ActionURL: "https://example.com/" + id, PlainText: "token" + id, Metadata: []byte(`{"kind":"generic"}`),
	}, nil); err != nil {
		t.Fatal(err)
	}
	if _, err := store.AddHighlight(model.Highlight{ID: "h_" + id, ItemID: id, Quote: "token" + id, Color: "amber"}); err != nil {
		t.Fatal(err)
	}
}

// actionPatch is what every client sends for an action.
func actionPatch(a shelf.Action) StatePatch {
	yes, no := true, false
	now := "2026-12-02T00:00:00Z"
	switch a {
	case shelf.Read:
		return StatePatch{ReadAtSet: true, ReadAt: &now}
	case shelf.Unread:
		return StatePatch{ReadAtSet: true}
	case shelf.Later:
		return StatePatch{InLater: &yes, ReadAtSet: true}
	case shelf.Unlater:
		return StatePatch{InLater: &no}
	case shelf.Favorite:
		return StatePatch{Favorite: &yes}
	case shelf.Unfavorite:
		return StatePatch{Favorite: &no}
	case shelf.Trash:
		return StatePatch{Trash: &yes}
	default:
		return StatePatch{Trash: &no}
	}
}

func facets(s model.UserItemState) shelf.State {
	return shelf.State{Read: s.ReadAt != nil, Later: s.InLater, Favorite: s.FavoritedAt != nil, Trashed: s.TrashedAt != nil}
}

func setFacets(t *testing.T, store *Store, id string, want shelf.State) {
	t.Helper()
	var actions []shelf.Action
	if want.Favorite {
		actions = append(actions, shelf.Favorite)
	}
	if want.Later {
		actions = append(actions, shelf.Later)
	}
	if want.Read {
		actions = append(actions, shelf.Read)
	}
	if want.Trashed {
		actions = append(actions, shelf.Trash)
	}
	var got model.UserItemState
	for _, a := range actions {
		var err error
		if got, err = store.PatchState(id, actionPatch(a)); err != nil {
			t.Fatal(err)
		}
	}
	if len(actions) > 0 && facets(got) != want {
		t.Fatalf("set %+v, got %+v", want, facets(got))
	}
}

// membership asks the server's real list queries which lists hold id.
func membership(t *testing.T, store *Store, id string) []shelf.ListID {
	t.Helper()
	has := func(rows []model.ItemRow, err error) bool {
		if err != nil {
			t.Fatal(err)
		}
		for _, row := range rows {
			if row.Item.ID == id {
				return true
			}
		}
		return false
	}
	groups, err := store.HighlightGroups("", nil, "", 200, 0)
	if err != nil {
		t.Fatal(err)
	}
	inHighlights := false
	for _, g := range groups {
		inHighlights = inHighlights || g.Item.ID == id
	}
	checks := map[shelf.ListID]bool{
		shelf.Feed:       has(store.DayItems(specDay, "", "")),
		shelf.LaterList:  has(store.Later()),
		shelf.ReadList:   has(store.Read("", 200, 0)),
		shelf.Favorites:  has(store.Favorites("", 200, 0)),
		shelf.TrashList:  has(store.Trash("", 200, 0)),
		shelf.Search:     has(store.Search(MatchQuery("token"+id), 200, 0)),
		shelf.Highlights: inHighlights,
	}
	var out []shelf.ListID
	for _, list := range shelf.Lists {
		if checks[list.ID] {
			out = append(out, list.ID)
		}
	}
	return out
}

func TestLibrarySpec(t *testing.T) {
	store := openTestDB(t)
	if _, err := store.InsertSource(model.Source{
		ID: "src_spec", Name: "Spec", SourceType: "rss", Folder: "RSS", DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: true,
	}); err != nil {
		t.Fatal(err)
	}
	spec := librarySpec{Lists: map[shelf.ListID]specList{}}
	for _, list := range shelf.Lists {
		spec.Lists[list.ID] = specList{SortKey: list.SortKey, Fixed: list.Fixed()}
	}
	for i, state := range shelf.States() {
		id := fmt.Sprintf("s%02d", i)
		specItem(t, store, id)
		setFacets(t, store, id, state)
		entry := specState{State: state, Lists: membership(t, store, id), Available: shelf.Available(state), Apply: map[shelf.Action]shelf.State{}}
		var model []shelf.ListID
		for _, list := range shelf.Lists {
			if list.Member(state) {
				model = append(model, list.ID)
			}
		}
		if !reflect.DeepEqual(model, entry.Lists) {
			t.Errorf("%+v: shelf says %v, SQL says %v", state, model, entry.Lists)
		}
		for _, a := range shelf.Actions {
			target := fmt.Sprintf("%s_%s", id, a)
			specItem(t, store, target)
			setFacets(t, store, target, state)
			after, err := store.PatchState(target, actionPatch(a))
			if err != nil {
				t.Fatal(err)
			}
			entry.Apply[a] = facets(after)
			if got := shelf.Apply(state, a); got != entry.Apply[a] {
				t.Errorf("%+v %s: shelf.Apply gives %+v, PatchState gives %+v", state, a, got, entry.Apply[a])
			}
		}
		spec.States = append(spec.States, entry)
	}

	out, err := json.MarshalIndent(spec, "", "  ")
	if err != nil {
		t.Fatal(err)
	}
	out = append(out, '\n')
	path := filepath.Join("..", "..", "spec", "library.json")
	if *updateSpec {
		if err := os.WriteFile(path, out, 0o644); err != nil {
			t.Fatal(err)
		}
		return
	}
	saved, err := os.ReadFile(path)
	if err != nil || !bytes.Equal(saved, out) {
		t.Fatalf("spec/library.json is out of date; run go test ./internal/db -run TestLibrarySpec -update")
	}
}

// Each list sorts by its sortKey, newest first, whatever the publish order.
func TestLibrarySortKeys(t *testing.T) {
	store := openTestDB(t)
	if _, err := store.InsertSource(model.Source{
		ID: "src_spec", Name: "Spec", SourceType: "rss", Folder: "RSS", DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: true,
	}); err != nil {
		t.Fatal(err)
	}
	columns := map[string]string{"savedAt": "saved_at", "readAt": "read_at", "favoritedAt": "favorited_at", "trashedAt": "trashed_at"}
	queries := map[shelf.ListID]func() ([]model.ItemRow, error){
		shelf.LaterList: store.Later,
		shelf.ReadList:  func() ([]model.ItemRow, error) { return store.Read("", 10, 0) },
		shelf.Favorites: func() ([]model.ItemRow, error) { return store.Favorites("", 10, 0) },
		shelf.TrashList: func() ([]model.ItemRow, error) { return store.Trash("", 10, 0) },
	}
	for _, list := range shelf.Lists {
		query, ok := queries[list.ID]
		if !ok {
			continue
		}
		state := shelf.State{}
		switch list.ID {
		case shelf.LaterList:
			state.Later = true
		case shelf.ReadList:
			state.Read = true
		case shelf.Favorites:
			state.Favorite = true
		case shelf.TrashList:
			state.Trashed = true
		}
		// Older by publish time, newer by sortKey.
		old, recent := string(list.ID)+"old", string(list.ID)+"new"
		for _, id := range []string{old, recent} {
			specItem(t, store, id)
			setFacets(t, store, id, state)
		}
		if _, err := store.SQL.Exec(`UPDATE items SET published_at = ? WHERE id = ?`, "2026-11-01T00:00:00Z", old); err != nil {
			t.Fatal(err)
		}
		column := columns[list.SortKey]
		if _, err := store.SQL.Exec(`UPDATE user_item_state SET `+column+` = ? WHERE item_id = ?`, "2027-01-02T00:00:00Z", old); err != nil {
			t.Fatal(err)
		}
		if _, err := store.SQL.Exec(`UPDATE user_item_state SET `+column+` = ? WHERE item_id = ?`, "2027-01-01T00:00:00Z", recent); err != nil {
			t.Fatal(err)
		}
		rows, err := query()
		if err != nil {
			t.Fatal(err)
		}
		if len(rows) != 2 || rows[0].Item.ID != old {
			t.Errorf("%s does not sort by %s", list.ID, list.SortKey)
		}
		// Clear for the next list.
		for _, id := range []string{old, recent} {
			if _, err := store.SQL.Exec(`UPDATE user_item_state SET in_later = 0, saved_at = NULL, read_at = NULL, favorited_at = NULL, trashed_at = NULL WHERE item_id = ?`, id); err != nil {
				t.Fatal(err)
			}
		}
	}
}
