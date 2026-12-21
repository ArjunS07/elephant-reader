// Package shelf is the library model: which lists an item belongs to, what
// each list is sorted by, and how actions change an item's state. The web
// app (src/lib/shelf.ts) and ElephantKit (Shelf.swift) carry the same model;
// spec/library.json, generated from the database by the db package's
// TestLibrarySpec, keeps the three in step. See docs/library-model.md.
package shelf

// State is an item's state reduced to the facets lists are built from.
type State struct {
	Read     bool `json:"read"`
	Later    bool `json:"later"`
	Favorite bool `json:"favorite"`
	Trashed  bool `json:"trashed"`
}

// Valid reports whether the state can exist: Read and Later exclude each other.
func (s State) Valid() bool { return !(s.Read && s.Later) }

// States lists every valid state, in a fixed order.
func States() []State {
	var out []State
	for bits := 0; bits < 16; bits++ {
		s := State{Read: bits&1 != 0, Later: bits&2 != 0, Favorite: bits&4 != 0, Trashed: bits&8 != 0}
		if s.Valid() {
			out = append(out, s)
		}
	}
	return out
}

type Action string

const (
	Read       Action = "read"
	Unread     Action = "unread"
	Later      Action = "later"
	Unlater    Action = "unlater"
	Favorite   Action = "favorite"
	Unfavorite Action = "unfavorite"
	Trash      Action = "trash"
	Restore    Action = "restore"
)

var Actions = []Action{Read, Unread, Later, Unlater, Favorite, Unfavorite, Trash, Restore}

// Apply is the one definition of what an action does.
//
// Read and Later exclude each other: reading leaves Later, saving to Later
// unreads. Trashing keeps the rest of the state, so restoring puts the item
// back where it was. A trashed item is frozen: only Restore, or saving it to
// Later again (which restores it), changes it.
func Apply(s State, a Action) State {
	if s.Trashed && a != Restore && a != Later {
		return s
	}
	switch a {
	case Read:
		s.Read, s.Later = true, false
	case Unread:
		s.Read = false
	case Later:
		s.Later, s.Read, s.Trashed = true, false, false
	case Unlater:
		s.Later = false
	case Favorite:
		s.Favorite = true
	case Unfavorite:
		s.Favorite = false
	case Trash:
		s.Trashed = true
	case Restore:
		s.Trashed = false
	}
	return s
}

// Available lists the actions a surface may offer for an item: those that
// change it. A trashed item offers Restore alone.
func Available(s State) []Action {
	if s.Trashed {
		return []Action{Restore}
	}
	var out []Action
	for _, a := range Actions {
		if a != Restore && Apply(s, a) != s {
			out = append(out, a)
		}
	}
	return out
}

type ListID string

const (
	Feed       ListID = "feed"
	LaterList  ListID = "later"
	ReadList   ListID = "read"
	Favorites  ListID = "favorites"
	TrashList  ListID = "trash"
	Search     ListID = "search"
	Highlights ListID = "highlights"
)

// List is a list's definition: who belongs, and the time it sorts by.
// Everything else about a list is derived from these.
type List struct {
	ID      ListID
	SortKey string
	Member  func(State) bool
}

func notTrashed(s State) bool { return !s.Trashed }

var Lists = []List{
	{Feed, "publishedAt", notTrashed},
	{LaterList, "savedAt", func(s State) bool { return s.Later && !s.Trashed }},
	{ReadList, "readAt", func(s State) bool { return s.Read && !s.Trashed }},
	{Favorites, "favoritedAt", func(s State) bool { return s.Favorite && !s.Trashed }},
	{TrashList, "trashedAt", func(s State) bool { return s.Trashed }},
	{Search, "publishedAt", notTrashed},
	// Articles with highlights, by their newest highlight.
	{Highlights, "highlightedAt", notTrashed},
}

// Fixed returns the facets that have the same value on every row a list can
// hold. A row needs no mark for a fixed facet.
func (l List) Fixed() map[string]bool {
	out := map[string]bool{}
	facets := map[string]func(State) bool{
		"read":     func(s State) bool { return s.Read },
		"later":    func(s State) bool { return s.Later },
		"favorite": func(s State) bool { return s.Favorite },
		"trashed":  func(s State) bool { return s.Trashed },
	}
	for name, get := range facets {
		seen := map[bool]bool{}
		for _, s := range States() {
			if l.Member(s) {
				seen[get(s)] = true
			}
		}
		if len(seen) == 1 {
			for v := range seen {
				out[name] = v
			}
		}
	}
	return out
}
