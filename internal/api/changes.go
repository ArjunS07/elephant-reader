package api

import (
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"strings"
	"time"

	"elephant/internal/db"
	"elephant/internal/model"
)

// A change is one thing the reader did: exactly one of its fields is set.
// The apps keep a queue of these and send it when they can, so a change made
// offline arrives late. See "Changes" in docs/library-model.md.
type change struct {
	State *struct {
		ItemID string     `json:"itemId"`
		Patch  statePatch `json:"patch"`
	} `json:"state"`
	AddHighlight *struct {
		Highlight newHighlight `json:"highlight"`
	} `json:"addHighlight"`
	EditHighlight *struct {
		ID    string  `json:"id"`
		Note  *string `json:"note"`
		Color *string `json:"color"`
	} `json:"editHighlight"`
	RemoveHighlight *struct {
		ID string `json:"id"`
	} `json:"removeHighlight"`
	Preferences *struct {
		Patch preferencesPatch `json:"patch"`
	} `json:"preferences"`
}

type changeResult struct {
	Status      int                  `json:"status"`
	Error       string               `json:"error,omitempty"`
	State       *model.UserItemState `json:"state,omitempty"`
	Highlight   *model.Highlight     `json:"highlight,omitempty"`
	Preferences *model.Preferences   `json:"preferences,omitempty"`
}

// changes applies a client's queued changes in order. Each has its age in
// seconds rather than a time, so a device with a wrong clock still orders
// correctly against the others. Each gets its own result, and a refused one
// doesn't hold up the rest. If the server itself fails, the results stop
// there, and the client sends the remaining changes again.
func (s *Server) changes(w http.ResponseWriter, r *http.Request) {
	received := time.Now()
	var body struct {
		Changes []struct {
			Age    float64         `json:"age"`
			Change json.RawMessage `json:"change"`
		} `json:"changes"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	results := make([]changeResult, 0, len(body.Changes))
	for _, entry := range body.Changes {
		// Past a year the order no longer matters, and a huge age would
		// overflow a Duration.
		age := time.Duration(min(max(entry.Age, 0), 365*24*3600) * float64(time.Second))
		result, err := s.applyChange(entry.Change, received.Add(-age))
		var invalid invalidError
		switch {
		case err == nil:
			result.Status = http.StatusOK
		case errors.Is(err, db.ErrNotFound):
			result = changeResult{Status: http.StatusNotFound, Error: "not found"}
		case errors.As(err, &invalid):
			result = changeResult{Status: http.StatusBadRequest, Error: err.Error()}
		default:
			log.Printf("changes: %v", err)
			if len(results) == 0 {
				writeError(w, http.StatusInternalServerError, "could not save changes")
				return
			}
			writeJSON(w, http.StatusOK, map[string]any{"results": results})
			return
		}
		results = append(results, result)
	}
	writeJSON(w, http.StatusOK, map[string]any{"results": results})
}

func (s *Server) applyChange(raw json.RawMessage, at time.Time) (changeResult, error) {
	var c change
	if err := json.Unmarshal(raw, &c); err != nil {
		return changeResult{}, invalidError("invalid change: " + err.Error())
	}
	switch {
	case c.State != nil:
		patch := db.StatePatch(c.State.Patch)
		patch.At = at
		state, err := s.Store.PatchState(c.State.ItemID, patch)
		return changeResult{State: &state}, err
	case c.AddHighlight != nil:
		highlight, err := s.saveHighlight(c.AddHighlight.Highlight, at)
		return changeResult{Highlight: &highlight}, err
	case c.EditHighlight != nil:
		edit := c.EditHighlight
		highlight, err := s.editHighlight(edit.ID, edit.Note, edit.Color, at)
		return changeResult{Highlight: &highlight}, err
	case c.RemoveHighlight != nil:
		// Already gone is what was asked for.
		err := s.Store.DeleteHighlight(c.RemoveHighlight.ID)
		if errors.Is(err, db.ErrNotFound) {
			err = nil
		}
		return changeResult{}, err
	case c.Preferences != nil:
		prefs, err := s.savePreferences(c.Preferences.Patch, at)
		return changeResult{Preferences: &prefs}, err
	}
	return changeResult{}, invalidError("unknown change")
}

// invalidError is a change the server will never accept, however often it's sent.
type invalidError string

func (e invalidError) Error() string { return string(e) }

// statePatch decodes a state change. A field left out stays as it is, while
// readAt may also be null, which marks the item unread.
type statePatch db.StatePatch

func (p *statePatch) UnmarshalJSON(data []byte) error {
	var body struct {
		InLater      *bool           `json:"inLater"`
		SavedAt      string          `json:"savedAt"`
		ReadAt       json.RawMessage `json:"readAt"`
		ReadProgress *float64        `json:"readProgress"`
		Favorite     *bool           `json:"favorite"`
		FavoritedAt  string          `json:"favoritedAt"`
		Trash        *bool           `json:"trash"`
	}
	if err := json.Unmarshal(data, &body); err != nil {
		return err
	}
	*p = statePatch{InLater: body.InLater, SavedAt: body.SavedAt, Favorite: body.Favorite, FavoritedAt: body.FavoritedAt, Trash: body.Trash}
	// An absent field leaves the RawMessage nil; an explicit null is "null".
	if body.ReadAt != nil {
		p.ReadAtSet = true
		if err := json.Unmarshal(body.ReadAt, &p.ReadAt); err != nil {
			return err
		}
	}
	if body.ReadProgress != nil {
		p.ProgressSet, p.ReadProgress = true, *body.ReadProgress
	}
	for _, at := range []string{body.SavedAt, body.FavoritedAt} {
		if _, err := time.Parse(time.RFC3339, at); at != "" && err != nil {
			return fmt.Errorf("%q is not a time", at)
		}
	}
	return nil
}

type newHighlight struct {
	ID     string `json:"id"`
	ItemID string `json:"itemId"`
	Quote  string `json:"quote"`
	Prefix string `json:"prefix"`
	Suffix string `json:"suffix"`
	Note   string `json:"note"`
	Color  string `json:"color"`
}

// saveHighlight adds a highlight made at a time, zero for now.
func (s *Server) saveHighlight(h newHighlight, at time.Time) (model.Highlight, error) {
	if strings.TrimSpace(h.Quote) == "" {
		return model.Highlight{}, invalidError("quote is required")
	}
	if h.ID == "" {
		h.ID = model.NewID("hl_")
	}
	if h.Color == "" {
		h.Color = "amber"
	}
	if !validHighlightColor(h.Color) {
		return model.Highlight{}, invalidError("invalid highlight color")
	}
	created := ""
	if !at.IsZero() {
		created = at.UTC().Format(time.RFC3339Nano)
	}
	return s.Store.AddHighlight(model.Highlight{
		ID: h.ID, ItemID: h.ItemID, Quote: h.Quote, Prefix: h.Prefix, Suffix: h.Suffix,
		Note: h.Note, Color: h.Color, CreatedAt: created,
	})
}

func (s *Server) editHighlight(id string, note, color *string, at time.Time) (model.Highlight, error) {
	if color != nil && !validHighlightColor(*color) {
		return model.Highlight{}, invalidError("invalid highlight color")
	}
	return s.Store.PatchHighlight(id, note, color, at)
}

type preferencesPatch struct {
	Theme         *string  `json:"theme"`
	FontFamily    *string  `json:"fontFamily"`
	FontSize      *float64 `json:"fontSize"`
	LineHeight    *float64 `json:"lineHeight"`
	ColumnWidth   *string  `json:"columnWidth"`
	Align         *string  `json:"align"`
	LetterSpacing *float64 `json:"letterSpacing"`
}

func (s *Server) savePreferences(patch preferencesPatch, at time.Time) (model.Preferences, error) {
	current, err := s.Store.GetPreferences()
	if err != nil {
		return current, err
	}
	for _, choice := range []struct {
		value *string
		valid func(string) bool
		field *string
		name  string
	}{
		{patch.Theme, model.ValidTheme, &current.Theme, "theme"},
		{patch.FontFamily, model.ValidFont, &current.FontFamily, "font"},
		{patch.ColumnWidth, model.ValidWidth, &current.ColumnWidth, "width"},
		{patch.Align, model.ValidAlign, &current.Align, "align"},
	} {
		if choice.value == nil {
			continue
		}
		if !choice.valid(*choice.value) {
			return current, invalidError("invalid " + choice.name)
		}
		*choice.field = *choice.value
	}
	if patch.FontSize != nil {
		current.FontSize = min(max(*patch.FontSize, 15), 26)
	}
	if patch.LineHeight != nil {
		current.LineHeight = roundStep(min(max(*patch.LineHeight, 1.5), 1.85), 0.05)
	}
	if patch.LetterSpacing != nil {
		current.LetterSpacing = roundStep(min(max(*patch.LetterSpacing, -0.02), 0.08), 0.01)
	}
	return s.Store.SavePreferences(current, at)
}
