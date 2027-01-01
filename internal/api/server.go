package api

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"elephant/internal/db"
	"elephant/internal/ingest"
	"elephant/internal/model"
)

type Server struct {
	Store        *db.Store
	Ingest       *ingest.Service
	Token        string
	Passphrase   string
	InboundToken string
	Inbox        string
	CORSOrigin   string
	EmbedModel   string
	macKey       []byte
	limiter      *rateLimiter
	tasteState   tasteCache
}

// Options configures API authentication and the feed client.
// HTTPClient replaces the SSRF-safe feed client. Tests set it so they can
// fetch from httptest.NewServer, which listens on loopback.
type Options struct {
	Token      string
	Passphrase string
	CORSOrigin string
	// InboundToken is the Basic auth password the mail service sends to
	// /v1/inbound/email. It opens nothing else.
	InboundToken string
	// Inbox is the address newsletters are sent to, shown on Sources.
	Inbox      string
	HTTPClient *http.Client
	// Service is the feed syncer the handler and startup catch-up share.
	// Nil creates one. HTTPClient, when set, replaces that service's client
	// so tests can fetch loopback URLs the SSRF dialer refuses.
	Service *ingest.Service
	// EmbedModel names the stored item vectors the feed ranker uses. Empty
	// means none: the ranker computes TF-IDF vectors instead.
	EmbedModel string
}

func NewOptions(store *db.Store, opt Options) http.Handler {
	svc := opt.Service
	if svc == nil {
		svc = ingest.New(store)
	}
	if opt.HTTPClient != nil {
		svc.HTTP = opt.HTTPClient
	}
	s := &Server{
		Store:        store,
		Ingest:       svc,
		Token:        opt.Token,
		Passphrase:   opt.Passphrase,
		CORSOrigin:   strings.TrimSpace(opt.CORSOrigin),
		InboundToken: opt.InboundToken,
		Inbox:        strings.TrimSpace(opt.Inbox),
		EmbedModel:   opt.EmbedModel,
		limiter:      newRateLimiter(sessionAttemptLimit, sessionAttemptWindow),
	}
	if secret := s.loginSecret(); secret != "" {
		s.macKey = sessionMACKey(secret)
	}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /v1/health", s.health)
	mux.HandleFunc("GET /v1/session", s.getSession)
	mux.HandleFunc("POST /v1/session", s.postSession)
	mux.HandleFunc("DELETE /v1/session", s.deleteSession)
	mux.HandleFunc("POST /v1/ingest", s.ingest)
	mux.HandleFunc("GET /v1/feed", s.feed)
	mux.HandleFunc("GET /v1/tune", s.tuneStatus)
	mux.HandleFunc("GET /v1/tune/item-pair", s.tuneItemPair)
	mux.HandleFunc("POST /v1/tune/picks", s.tunePick)
	mux.HandleFunc("GET /v1/later", s.later)
	mux.HandleFunc("GET /v1/read", s.read)
	mux.HandleFunc("GET /v1/items/{id}", s.item)
	mux.HandleFunc("PATCH /v1/items/{id}/state", s.patchState)
	mux.HandleFunc("POST /v1/items/read", s.markRead)
	mux.HandleFunc("POST /v1/items/{id}/highlights", s.addHighlight)
	mux.HandleFunc("GET /v1/highlights", s.listHighlights)
	mux.HandleFunc("PATCH /v1/highlights/{id}", s.patchHighlight)
	mux.HandleFunc("DELETE /v1/highlights/{id}", s.deleteHighlight)
	mux.HandleFunc("GET /v1/folders", s.listFolders)
	mux.HandleFunc("POST /v1/folders", s.createFolder)
	mux.HandleFunc("PATCH /v1/folders/{id}", s.patchFolder)
	mux.HandleFunc("DELETE /v1/folders/{id}", s.deleteFolder)
	mux.HandleFunc("GET /v1/folders/{id}/rules", s.folderRules)
	mux.HandleFunc("PUT /v1/folders/{id}/rules", s.putFolderRules)
	mux.HandleFunc("POST /v1/folders/{id}/preview", s.previewFolder)
	mux.HandleFunc("POST /v1/folders/{id}/seen", s.folderSeen)
	mux.HandleFunc("GET /v1/sources", s.listSources)
	mux.HandleFunc("GET /v1/sources/export", s.exportSources)
	mux.HandleFunc("POST /v1/sources/import", s.importSources)
	mux.HandleFunc("POST /v1/sources", s.createSource)
	mux.HandleFunc("PATCH /v1/sources/{id}", s.patchSource)
	mux.HandleFunc("DELETE /v1/sources/{id}", s.deleteSource)
	mux.HandleFunc("POST /v1/sources/{id}/sync", s.syncOne)
	mux.HandleFunc("GET /v1/sources/{id}/items", s.sourceItems)
	mux.HandleFunc("GET /v1/sync/status", s.syncStatus)
	mux.HandleFunc("POST /v1/sync", s.syncAll)
	mux.HandleFunc("POST "+inboundPath, s.inbound)
	mux.HandleFunc("GET /v1/preferences", s.getPrefs)
	mux.HandleFunc("PATCH /v1/preferences", s.patchPrefs)
	return s.auth(mux)
}

func (s *Server) health(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) ingest(w http.ResponseWriter, r *http.Request) {
	body, err := io.ReadAll(io.LimitReader(r.Body, 8<<20))
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	items, prefix, err := decodeIngest(body)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	results, err := s.Ingest.Ingest(r.Context(), items)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	out := make([]model.Item, 0, len(results))
	// Whether each item is new, so a client's Undo only removes what this
	// request added.
	created := make([]bool, 0, len(results))
	for _, result := range results {
		out = append(out, result.Item)
		created = append(created, result.Created)
	}
	resp := map[string]any{"items": out, "created": created}
	if prefix != "" {
		keep := make([]string, 0, len(items))
		for _, item := range items {
			if strings.HasPrefix(item.ExternalID, prefix) {
				keep = append(keep, item.ExternalID)
			}
		}
		deleted, err := s.Store.DeleteByExternalIDPrefixExcept(prefix, keep)
		if err != nil {
			writeStoreError(w, err)
			return
		}
		resp["deleted"] = deleted
	}
	writeJSON(w, http.StatusOK, resp)
}

func (s *Server) feed(w http.ResponseWriter, r *http.Request) {
	folder := r.URL.Query().Get("folder")
	sourceID := r.URL.Query().Get("sourceId")
	day := strings.TrimSpace(r.URL.Query().Get("day"))
	order := r.URL.Query().Get("order")
	if order != "" && order != "newest" && order != "mixed" {
		writeError(w, http.StatusBadRequest, "order must be newest or mixed")
		return
	}
	counts, err := s.Store.Counts(folder, sourceID)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	earliest, latest, days := db.Days(counts)
	if day == "" {
		day = latest
	} else if !validDay(day) {
		writeError(w, http.StatusBadRequest, "day must be YYYY-MM-DD")
		return
	}
	items := []model.ItemRow{}
	if day != "" {
		items, err = s.Store.DayItems(day, folder, sourceID)
		if err != nil {
			writeStoreError(w, err)
			return
		}
		// One source is already one stream; mixing only reorders by time.
		if order == "mixed" && sourceID == "" {
			items, err = s.mixed(items)
			if err != nil {
				writeStoreError(w, err)
				return
			}
		}
	}
	prev, next := db.NeighborDays(days, day)
	var earliestPtr, latestPtr *string
	if earliest != "" {
		earliestPtr = &earliest
		latestPtr = &latest
	}
	if counts == nil {
		counts = map[string]int{}
	}
	writeJSONCached(w, r, model.Feed{
		Day:      day,
		PrevDay:  prev,
		NextDay:  next,
		Earliest: earliestPtr,
		Latest:   latestPtr,
		Counts:   counts,
		Items:    items,
	})
}

func (s *Server) later(w http.ResponseWriter, r *http.Request) {
	items, err := s.Store.Later()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": items})
}

func (s *Server) read(w http.ResponseWriter, r *http.Request) {
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	limit := atoiDefault(r.URL.Query().Get("limit"), 50)
	offset := atoiDefault(r.URL.Query().Get("offset"), 0)
	match := ""
	if q != "" {
		match = db.MatchQuery(q)
		if match == "" {
			writeJSON(w, http.StatusOK, map[string]any{"items": []model.ItemRow{}, "limit": limit, "offset": offset})
			return
		}
	}
	// scope=all searches every item; scope=favorites lists favorites, read or
	// not; scope=trash lists the trash; the default lists or searches what
	// you have read. Only scope=trash includes trashed items.
	var items []model.ItemRow
	var err error
	switch scope := r.URL.Query().Get("scope"); {
	case scope == "favorites":
		items, err = s.Store.Favorites(match, limit, offset)
	case scope == "trash":
		items, err = s.Store.Trash(match, limit, offset)
	case scope == "all" && match != "":
		items, err = s.Store.Search(match, limit, offset)
	default:
		items, err = s.Store.Read(match, limit, offset)
	}
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": items, "limit": limit, "offset": offset})
}

func (s *Server) item(w http.ResponseWriter, r *http.Request) {
	item, source, state, highlights, err := s.Store.GetItem(r.PathValue("id"))
	if err != nil {
		writeStoreError(w, err)
		return
	}
	// A Hacker News link fetches its article the first time it opens.
	if s.Ingest != nil && ingest.NeedsArticle(item) {
		if err := s.Ingest.FillArticle(r.Context(), item); err != nil {
			log.Printf("article %s: %v", item.CanonicalURL, err)
		}
		if item, source, state, highlights, err = s.Store.GetItem(item.ID); err != nil {
			writeStoreError(w, err)
			return
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"item":       item,
		"source":     source,
		"state":      state,
		"highlights": highlights,
	})
}

// markRead marks many items read at once, for "Mark all read". It follows the
// same rules as patching each item: read items leave Later.
func (s *Server) markRead(w http.ResponseWriter, r *http.Request) {
	var body struct {
		IDs    []string `json:"ids"`
		ReadAt string   `json:"readAt"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	if len(body.IDs) == 0 || len(body.IDs) > 1000 {
		writeError(w, http.StatusBadRequest, "ids must list 1 to 1000 items")
		return
	}
	if body.ReadAt == "" {
		body.ReadAt = db.Now()
	}
	states := make(map[string]model.UserItemState, len(body.IDs))
	for _, id := range body.IDs {
		readAt := body.ReadAt
		state, err := s.Store.PatchState(id, db.StatePatch{ReadAtSet: true, ReadAt: &readAt})
		if errors.Is(err, db.ErrNotFound) {
			continue
		}
		if err != nil {
			writeStoreError(w, err)
			return
		}
		states[id] = state
	}
	writeJSON(w, http.StatusOK, map[string]any{"states": states})
}

func (s *Server) patchState(w http.ResponseWriter, r *http.Request) {
	var body map[string]json.RawMessage
	if !decodeJSON(w, r, &body) {
		return
	}
	patch := db.StatePatch{}
	if raw, ok := body["inLater"]; ok {
		var v bool
		if err := json.Unmarshal(raw, &v); err != nil {
			writeError(w, http.StatusBadRequest, "inLater must be a boolean")
			return
		}
		patch.InLater = &v
	}
	if raw, ok := body["readAt"]; ok {
		patch.ReadAtSet = true
		if string(raw) != "null" {
			var v string
			if err := json.Unmarshal(raw, &v); err != nil {
				writeError(w, http.StatusBadRequest, "readAt must be a string or null")
				return
			}
			patch.ReadAt = &v
		}
	}
	if raw, ok := body["favorite"]; ok {
		var v bool
		if err := json.Unmarshal(raw, &v); err != nil {
			writeError(w, http.StatusBadRequest, "favorite must be a boolean")
			return
		}
		patch.Favorite = &v
	}
	if raw, ok := body["trash"]; ok {
		var v bool
		if err := json.Unmarshal(raw, &v); err != nil {
			writeError(w, http.StatusBadRequest, "trash must be a boolean")
			return
		}
		patch.Trash = &v
	}
	if raw, ok := body["readProgress"]; ok {
		var v float64
		if err := json.Unmarshal(raw, &v); err != nil {
			writeError(w, http.StatusBadRequest, "readProgress must be a number")
			return
		}
		patch.ProgressSet = true
		patch.ReadProgress = v
	}
	state, err := s.Store.PatchState(r.PathValue("id"), patch)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, state)
}

func (s *Server) addHighlight(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ID     string `json:"id"`
		Quote  string `json:"quote"`
		Prefix string `json:"prefix"`
		Suffix string `json:"suffix"`
		Note   string `json:"note"`
		Color  string `json:"color"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	if strings.TrimSpace(body.Quote) == "" {
		writeError(w, http.StatusBadRequest, "quote is required")
		return
	}
	if body.ID == "" {
		body.ID = model.NewID("hl_")
	}
	if body.Color == "" {
		body.Color = "amber"
	}
	if !validHighlightColor(body.Color) {
		writeError(w, http.StatusBadRequest, "invalid highlight color")
		return
	}
	highlight, err := s.Store.AddHighlight(model.Highlight{
		ID:     body.ID,
		ItemID: r.PathValue("id"),
		Quote:  body.Quote,
		Prefix: body.Prefix,
		Suffix: body.Suffix,
		Note:   body.Note,
		Color:  body.Color,
	})
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, highlight)
}

// listHighlights returns highlighted articles, the most recently highlighted
// first, each with its highlights in reading order. q searches titles,
// authors, quotes and notes; color keeps one color. limit and offset count
// articles.
func (s *Server) listHighlights(w http.ResponseWriter, r *http.Request) {
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	color := r.URL.Query().Get("color")
	limit := atoiDefault(r.URL.Query().Get("limit"), 50)
	offset := atoiDefault(r.URL.Query().Get("offset"), 0)
	if color != "" && !validHighlightColor(color) {
		writeError(w, http.StatusBadRequest, "invalid highlight color")
		return
	}
	match := ""
	var terms []string
	if q != "" {
		match = db.MatchQuery(q)
		if match == "" {
			writeJSON(w, http.StatusOK, map[string]any{"groups": []model.HighlightGroup{}, "limit": limit, "offset": offset})
			return
		}
		for _, field := range strings.Fields(q) {
			if field = strings.Trim(field, `"`); field != "" {
				terms = append(terms, field)
			}
		}
	}
	groups, err := s.Store.HighlightGroups(match, terms, color, limit, offset)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"groups": groups, "limit": limit, "offset": offset})
}

func (s *Server) patchHighlight(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Note  *string `json:"note"`
		Color *string `json:"color"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	if body.Color != nil && !validHighlightColor(*body.Color) {
		writeError(w, http.StatusBadRequest, "invalid highlight color")
		return
	}
	highlight, err := s.Store.PatchHighlight(r.PathValue("id"), body.Note, body.Color)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, highlight)
}

func validHighlightColor(color string) bool {
	switch color {
	case "amber", "coral", "sage", "lavender", "plum":
		return true
	default:
		return false
	}
}

func (s *Server) deleteHighlight(w http.ResponseWriter, r *http.Request) {
	if err := s.Store.DeleteHighlight(r.PathValue("id")); err != nil {
		writeStoreError(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) importSources(w http.ResponseWriter, r *http.Request) {
	format := r.URL.Query().Get("format")
	filename := ""
	var data []byte
	if strings.HasPrefix(r.Header.Get("Content-Type"), "multipart/form-data") {
		if err := r.ParseMultipartForm(8 << 20); err != nil {
			writeError(w, http.StatusBadRequest, "invalid upload")
			return
		}
		if value := r.FormValue("format"); value != "" {
			format = value
		}
		file, header, err := r.FormFile("file")
		if err != nil {
			writeError(w, http.StatusBadRequest, "file is required")
			return
		}
		defer file.Close()
		filename = header.Filename
		data, err = io.ReadAll(io.LimitReader(file, 8<<20))
		if err != nil {
			writeError(w, http.StatusBadRequest, "invalid upload")
			return
		}
	} else {
		var err error
		data, err = io.ReadAll(io.LimitReader(r.Body, 8<<20))
		if err != nil || len(bytes.TrimSpace(data)) == 0 {
			writeError(w, http.StatusBadRequest, "empty body")
			return
		}
	}
	result, err := ingest.ImportBytes(r.Context(), s.Store, data, ingest.ImportOptions{Filename: filename, Format: format})
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, result)
}

func (s *Server) listSources(w http.ResponseWriter, _ *http.Request) {
	sources, err := s.Store.ListSources()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"sources": sources, "inbox": s.Inbox})
}

func (s *Server) createSource(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ID              string         `json:"id"`
		Name            string         `json:"name"`
		SourceType      string         `json:"sourceType"`
		Folder          string         `json:"folder"`
		DefaultOpenMode string         `json:"defaultOpenMode"`
		DefaultQueue    string         `json:"defaultQueue"`
		FeedURL         string         `json:"feedUrl"`
		EmailAlias      string         `json:"emailAlias"`
		Config          map[string]any `json:"config"`
		Enabled         *bool          `json:"enabled"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	if strings.TrimSpace(body.Name) == "" || !model.ValidSourceType(body.SourceType) || strings.TrimSpace(body.Folder) == "" {
		writeError(w, http.StatusBadRequest, "name, sourceType, and folder are required")
		return
	}
	if body.DefaultOpenMode == "" {
		body.DefaultOpenMode = "reader"
	}
	if body.DefaultQueue == "" {
		body.DefaultQueue = "feed"
	}
	if !model.ValidOpenMode(body.DefaultOpenMode) || !model.ValidQueue(body.DefaultQueue) {
		writeError(w, http.StatusBadRequest, "invalid open mode or queue")
		return
	}
	if body.ID == "" {
		body.ID = s.Ingest.NewSourceID(body.Name)
	}
	sourceType, label := model.ByFormat(body.SourceType, body.Folder)
	enabled := true
	if body.Enabled != nil {
		enabled = *body.Enabled
	}
	source, err := s.Store.InsertSource(model.Source{
		ID:              body.ID,
		Name:            strings.TrimSpace(body.Name),
		SourceType:      sourceType,
		Folder:          label,
		DefaultOpenMode: body.DefaultOpenMode,
		DefaultQueue:    body.DefaultQueue,
		FeedURL:         body.FeedURL,
		EmailAlias:      body.EmailAlias,
		Config:          body.Config,
		Enabled:         enabled,
	})
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, source)
}

func (s *Server) patchSource(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Name            *string        `json:"name"`
		Folder          *string        `json:"folder"`
		DefaultOpenMode *string        `json:"defaultOpenMode"`
		DefaultQueue    *string        `json:"defaultQueue"`
		FeedURL         *string        `json:"feedUrl"`
		EmailAlias      *string        `json:"emailAlias"`
		Enabled         *bool          `json:"enabled"`
		Config          map[string]any `json:"config"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	if body.DefaultOpenMode != nil && !model.ValidOpenMode(*body.DefaultOpenMode) {
		writeError(w, http.StatusBadRequest, "invalid open mode")
		return
	}
	if body.DefaultQueue != nil && !model.ValidQueue(*body.DefaultQueue) {
		writeError(w, http.StatusBadRequest, "invalid queue")
		return
	}
	patch := db.SourcePatch{
		Name:            body.Name,
		Folder:          body.Folder,
		DefaultOpenMode: body.DefaultOpenMode,
		DefaultQueue:    body.DefaultQueue,
		FeedURL:         body.FeedURL,
		EmailAlias:      body.EmailAlias,
		Enabled:         body.Enabled,
		Config:          body.Config,
		HasConfig:       body.Config != nil,
	}
	source, err := s.Store.PatchSource(r.PathValue("id"), patch)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, source)
}

func (s *Server) deleteSource(w http.ResponseWriter, r *http.Request) {
	if err := s.Store.DeleteSource(r.PathValue("id")); err != nil {
		writeStoreError(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) syncOne(w http.ResponseWriter, r *http.Request) {
	result, err := s.Ingest.Sync(r.Context(), r.PathValue("id"))
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, result)
}

func (s *Server) sourceItems(w http.ResponseWriter, r *http.Request) {
	items, err := s.Store.SourceItems(r.PathValue("id"), atoiDefault(r.URL.Query().Get("limit"), 12))
	if err != nil {
		writeStoreError(w, err)
		return
	}
	if items == nil {
		items = []model.ItemRow{}
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": items})
}

func (s *Server) syncAll(w http.ResponseWriter, _ *http.Request) {
	// Detach from the request so closing the tab does not abort the job.
	writeJSON(w, http.StatusAccepted, s.Ingest.StartSync())
}

func (s *Server) syncStatus(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, s.Ingest.Status())
}

// maxEmail bounds an inbound message. CloudMailin's free plan stops at 512 KB
// of mail, which grows when its text and HTML are both escaped into JSON.
const maxEmail = 8 << 20

// inbound files one newsletter email, posted in CloudMailin's "JSON
// (Normalized)" format. The status tells the mail service what to do with the
// message: 2xx accepts it, 4xx bounces it, and 5xx has it tried again.
func (s *Server) inbound(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Headers map[string]headerValues `json:"headers"`
		HTML    string                  `json:"html"`
		Plain   string                  `json:"plain"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxEmail)).Decode(&body); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	header := func(name string) string { return body.Headers[name].original() }
	result, err := s.Ingest.InboundEmail(ingest.Email{
		From:      header("from"),
		Subject:   header("subject"),
		MessageID: header("message_id"),
		Date:      header("date"),
		HTML:      body.HTML,
		Text:      body.Plain,
	})
	switch {
	case errors.Is(err, ingest.ErrNoSender):
		writeError(w, http.StatusBadRequest, err.Error())
	case errors.Is(err, ingest.ErrSourcePaused):
		// Accepted and dropped: a bounce could end the subscription.
		w.WriteHeader(http.StatusNoContent)
	case err != nil:
		log.Printf("inbound email: %v", err)
		writeError(w, http.StatusInternalServerError, "could not store the email")
	default:
		writeJSON(w, http.StatusOK, map[string]any{"item": result.Item, "created": result.Created})
	}
}

// headerValues is an email header: a string, or a list when the message
// carries the header more than once, newest first.
type headerValues []string

func (h *headerValues) UnmarshalJSON(raw []byte) error {
	var one string
	if err := json.Unmarshal(raw, &one); err == nil {
		*h = headerValues{one}
		return nil
	}
	return json.Unmarshal(raw, (*[]string)(h))
}

// original is the value the sender wrote, before any relay added its own.
func (h headerValues) original() string {
	if len(h) == 0 {
		return ""
	}
	return strings.TrimSpace(h[len(h)-1])
}

func (s *Server) getPrefs(w http.ResponseWriter, _ *http.Request) {
	prefs, err := s.Store.GetPreferences()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, prefs)
}

func (s *Server) patchPrefs(w http.ResponseWriter, r *http.Request) {
	current, err := s.Store.GetPreferences()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	var body struct {
		Theme         *string  `json:"theme"`
		FontFamily    *string  `json:"fontFamily"`
		FontSize      *float64 `json:"fontSize"`
		LineHeight    *float64 `json:"lineHeight"`
		ColumnWidth   *string  `json:"columnWidth"`
		Align         *string  `json:"align"`
		LetterSpacing *float64 `json:"letterSpacing"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	if body.Theme != nil {
		if !model.ValidTheme(*body.Theme) {
			writeError(w, http.StatusBadRequest, "invalid theme")
			return
		}
		current.Theme = *body.Theme
	}
	if body.FontFamily != nil {
		if !model.ValidFont(*body.FontFamily) {
			writeError(w, http.StatusBadRequest, "invalid font")
			return
		}
		current.FontFamily = *body.FontFamily
	}
	if body.FontSize != nil {
		current.FontSize = min(max(*body.FontSize, 15), 26)
	}
	if body.LineHeight != nil {
		current.LineHeight = roundStep(min(max(*body.LineHeight, 1.5), 1.85), 0.05)
	}
	if body.ColumnWidth != nil {
		if !model.ValidWidth(*body.ColumnWidth) {
			writeError(w, http.StatusBadRequest, "invalid width")
			return
		}
		current.ColumnWidth = *body.ColumnWidth
	}
	if body.LetterSpacing != nil {
		current.LetterSpacing = roundStep(min(max(*body.LetterSpacing, -0.02), 0.08), 0.01)
	}
	if body.Align != nil {
		if !model.ValidAlign(*body.Align) {
			writeError(w, http.StatusBadRequest, "invalid align")
			return
		}
		current.Align = *body.Align
	}
	saved, err := s.Store.SavePreferences(current)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, saved)
}

func WithStatic(api http.Handler, dir string) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		setSecurityHeaders(w)
		if strings.HasPrefix(r.URL.Path, "/v1/") || r.URL.Path == "/v1" {
			api.ServeHTTP(w, r)
			return
		}
		if dir == "" || (r.Method != http.MethodGet && r.Method != http.MethodHead) {
			api.ServeHTTP(w, r)
			return
		}
		clean := filepath.Clean(r.URL.Path)
		if clean == "." || strings.Contains(clean, "..") {
			clean = "/"
		}
		target := filepath.Join(dir, clean)
		info, err := os.Stat(target)
		if err == nil && !info.IsDir() {
			setStaticCache(w, r.URL.Path, target)
			http.ServeFile(w, r, target)
			return
		}
		index := filepath.Join(dir, "index.html")
		if _, err := os.Stat(index); err != nil {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Cache-Control", "no-cache")
		http.ServeFile(w, r, index)
	})
}

func setStaticCache(w http.ResponseWriter, requestPath, target string) {
	switch filepath.Ext(target) {
	// Not in Go's built-in table, and the Alpine image has no mime.types.
	case ".woff2":
		w.Header().Set("Content-Type", "font/woff2")
	case ".webmanifest":
		w.Header().Set("Content-Type", "application/manifest+json")
	}
	switch {
	// The service worker and the page that registers it must update promptly.
	case filepath.Base(target) == "index.html" || filepath.Base(target) == "sw.js":
		w.Header().Set("Cache-Control", "no-cache")
	case strings.HasPrefix(requestPath, "/assets/"):
		w.Header().Set("Cache-Control", "public, max-age=31536000, immutable")
	case strings.HasPrefix(requestPath, "/fonts/"):
		w.Header().Set("Cache-Control", "public, max-age=2592000")
	}
}

func decodeIngest(body []byte) ([]model.IngestItem, string, error) {
	trimmed := strings.TrimSpace(string(body))
	if trimmed == "" {
		return nil, "", errors.New("empty body")
	}
	if strings.HasPrefix(trimmed, "[") {
		var items []model.IngestItem
		if err := json.Unmarshal(body, &items); err != nil {
			return nil, "", errors.New("invalid json")
		}
		return items, "", nil
	}
	var probe map[string]json.RawMessage
	if err := json.Unmarshal(body, &probe); err != nil {
		return nil, "", errors.New("invalid json")
	}
	prefix, err := decodeReplaceScope(probe)
	if err != nil {
		return nil, "", err
	}
	if raw, ok := probe["items"]; ok {
		if _, single := probe["canonicalUrl"]; !single {
			var items []model.IngestItem
			if err := json.Unmarshal(raw, &items); err != nil {
				return nil, "", errors.New("invalid json")
			}
			return items, prefix, nil
		}
	}
	if prefix != "" {
		return nil, "", errors.New("replaceScope requires an items array")
	}
	var item model.IngestItem
	if err := json.Unmarshal(body, &item); err != nil {
		return nil, "", errors.New("invalid json")
	}
	return []model.IngestItem{item}, "", nil
}

func decodeReplaceScope(probe map[string]json.RawMessage) (string, error) {
	raw, ok := probe["replaceScope"]
	if !ok || strings.TrimSpace(string(raw)) == "" || string(raw) == "null" {
		return "", nil
	}
	var scope struct {
		ExternalIDPrefix string `json:"externalIdPrefix"`
	}
	if err := json.Unmarshal(raw, &scope); err != nil {
		return "", errors.New("invalid replaceScope")
	}
	prefix := strings.TrimSpace(scope.ExternalIDPrefix)
	if !db.ValidDigestReplacePrefix(prefix) {
		return "", db.ErrInvalidReplaceScope
	}
	return prefix, nil
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(v)
}

// writeJSONCached writes v with a content ETag. ServeContent answers 304
// when the client already holds the same body, so revalidation is cheap.
func writeJSONCached(w http.ResponseWriter, r *http.Request, v any) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	sum := sha256.Sum256(buf.Bytes())
	w.Header().Set("ETag", `"`+hex.EncodeToString(sum[:12])+`"`)
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Content-Type", "application/json")
	http.ServeContent(w, r, "", time.Time{}, bytes.NewReader(buf.Bytes()))
}

// decodeJSON reads a request body of at most 1 MiB into v. On failure it
// writes a 400 and returns false.
func decodeJSON(w http.ResponseWriter, r *http.Request, v any) bool {
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20)).Decode(v); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return false
	}
	return true
}

func writeError(w http.ResponseWriter, status int, message string) {
	writeJSON(w, status, map[string]string{"error": message})
}

func writeStoreError(w http.ResponseWriter, err error) {
	if errors.Is(err, db.ErrNotFound) {
		writeError(w, http.StatusNotFound, "not found")
		return
	}
	writeError(w, http.StatusBadRequest, err.Error())
}

func validDay(day string) bool {
	if len(day) != 10 {
		return false
	}
	_, err := time.Parse("2006-01-02", day)
	return err == nil
}

func atoiDefault(v string, fallback int) int {
	n, err := strconv.Atoi(v)
	if err != nil {
		return fallback
	}
	return n
}

func roundStep(v, step float64) float64 {
	return math.Round(v/step) * step
}
