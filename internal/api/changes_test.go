package api

import (
	"encoding/json"
	"net/http"
	"testing"

	"elephant/internal/db"
	"elephant/internal/model"
)

type obj = map[string]any

func sendChanges(t *testing.T, post func(body any) *http.Response, changes ...obj) []changeResult {
	t.Helper()
	res := post(obj{"changes": changes})
	defer res.Body.Close()
	var body struct{ Results []changeResult }
	if err := json.NewDecoder(res.Body).Decode(&body); err != nil || res.StatusCode != http.StatusOK {
		t.Fatalf("status %d, %v", res.StatusCode, err)
	}
	if len(body.Results) != len(changes) {
		t.Fatalf("%d results for %d changes", len(body.Results), len(changes))
	}
	return body.Results
}

func state(age float64, patch obj) obj {
	return obj{"age": age, "change": obj{"state": obj{"itemId": "a", "patch": patch}}}
}

func TestChanges(t *testing.T) {
	server, store := newServer(t, "")
	defer server.Close()
	post := func(body any) *http.Response { return do(t, server, "POST", "/v1/changes", "", body) }
	if _, err := store.InsertSource(model.Source{ID: "s", Name: "S", SourceType: "rss", Folder: "RSS", DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: true}); err != nil {
		t.Fatal(err)
	}
	if _, err := store.InsertItem(db.ItemWrite{
		ID: "a", SourceID: "s", ExternalID: "a", CanonicalURL: "https://example.com/a", Title: "A", PublishedAt: "2026-12-01T10:00:00Z",
		PublishedDay: "2026-12-01", OpenMode: "reader", ActionURL: "https://example.com/a", PlainText: "text", Metadata: []byte(`{}`),
	}, nil); err != nil {
		t.Fatal(err)
	}
	const hour = 3600

	// Read offline, in the order it happened, all in one request.
	got := sendChanges(t, post,
		state(3*hour, obj{"inLater": true, "readAt": nil}),
		state(2*hour, obj{"readProgress": 0.4}),
		state(1*hour, obj{"readProgress": 1}),
		state(1*hour, obj{"readAt": "2026-12-05T10:00:00Z"}),
	)
	if s := got[3].State; s.InLater || s.ReadAt == nil || s.ReadProgress != 1 {
		t.Fatalf("finished offline: %+v", s)
	}

	// Another device changed the same parts since: those stand, and a part
	// it didn't touch still changes.
	got = sendChanges(t, post, state(2*hour, obj{"readAt": nil, "readProgress": 0.1, "favorite": true}))
	if s := got[0].State; s.ReadAt == nil || s.ReadProgress != 1 || s.FavoritedAt == nil {
		t.Fatalf("an older change won: %+v", s)
	}

	// The first change took its time arriving, so it is dated after the
	// second. They come from one device, and the second still wins.
	got = sendChanges(t, post, state(0, obj{"readAt": nil}), state(25, obj{"readAt": "2026-12-06T10:00:00Z"}))
	if s := got[1].State; s.ReadAt == nil {
		t.Fatalf("a slow request beat the change after it: %+v", s)
	}

	// Undo puts an item back in Later where it was, not at the top.
	got = sendChanges(t, post, state(0, obj{"inLater": true, "savedAt": "2026-12-03T00:00:00Z", "readAt": nil}))
	if s := got[0].State; !s.InLater || s.SavedAt == nil || *s.SavedAt != "2026-12-03T00:00:00Z" {
		t.Fatalf("undo: %+v", s)
	}

	// Trashed here just now. What was done before that still counts, under
	// the trash; afterwards the item is frozen.
	sendChanges(t, post, state(0, obj{"trash": true}))
	got = sendChanges(t, post, state(hour, obj{"favorite": false}), state(0, obj{"readAt": "2026-12-07T10:00:00Z"}))
	if s := got[1].State; s.TrashedAt == nil || s.FavoritedAt != nil || s.ReadAt != nil {
		t.Fatalf("trash: %+v", s)
	}
}

func TestHighlightChanges(t *testing.T) {
	server, store := newServer(t, "")
	defer server.Close()
	post := func(body any) *http.Response { return do(t, server, "POST", "/v1/changes", "", body) }
	if _, err := store.InsertSource(model.Source{ID: "s", Name: "S", SourceType: "rss", Folder: "RSS", DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: true}); err != nil {
		t.Fatal(err)
	}
	if _, err := store.InsertItem(db.ItemWrite{
		ID: "a", SourceID: "s", ExternalID: "a", CanonicalURL: "https://example.com/a", Title: "A", PublishedAt: "2026-12-01T10:00:00Z",
		PublishedDay: "2026-12-01", OpenMode: "reader", ActionURL: "https://example.com/a", PlainText: "text", Metadata: []byte(`{}`),
	}, nil); err != nil {
		t.Fatal(err)
	}
	add := obj{"age": 7200, "change": obj{"addHighlight": obj{"highlight": obj{"id": "h", "itemId": "a", "quote": "text", "color": "sage"}}}}
	edit := func(age float64, note string) obj {
		return obj{"age": age, "change": obj{"editHighlight": obj{"id": "h", "itemId": "a", "note": note}}}
	}
	remove := obj{"age": 0, "change": obj{"removeHighlight": obj{"id": "h", "itemId": "a"}}}

	// Made and then annotated offline; sent twice because the first answer
	// was lost. The refused change in the middle holds nothing up.
	for range 2 {
		got := sendChanges(t, post, add, obj{"age": 0, "change": obj{"someday": obj{}}}, edit(3600, "first"))
		if got[0].Status != 200 || got[1].Status != 400 || got[2].Highlight == nil || got[2].Highlight.Note != "first" {
			t.Fatalf("add and edit: %+v", got)
		}
	}
	if got := sendChanges(t, post, edit(5400, "older")); got[0].Highlight.Note != "first" {
		t.Fatalf("an older note won: %+v", got)
	}
	for range 2 {
		if got := sendChanges(t, post, remove); got[0].Status != 200 {
			t.Fatalf("remove: %+v", got)
		}
	}
	if got := sendChanges(t, post, edit(0, "late")); got[0].Status != 404 {
		t.Fatalf("edit after remove: %+v", got)
	}

	got := sendChanges(t, post,
		obj{"age": 0, "change": obj{"preferences": obj{"patch": obj{"theme": "dark"}}}},
		obj{"age": 7200, "change": obj{"preferences": obj{"patch": obj{"theme": "light"}}}},
		obj{"age": 0, "change": obj{"preferences": obj{"patch": obj{"theme": "plaid"}}}},
	)
	if got[1].Preferences.Theme != "dark" || got[2].Status != 400 {
		t.Fatalf("preferences: %+v", got)
	}
}
