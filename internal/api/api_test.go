package api

import (
	"bytes"
	"encoding/json"
	"errors"
	"math"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"elephant/internal/db"
	"elephant/internal/model"
)

func newServer(t *testing.T, token string) (*httptest.Server, *db.Store) {
	t.Helper()
	loc, err := time.LoadLocation("America/Los_Angeles")
	if err != nil {
		t.Fatal(err)
	}
	store, err := db.Open(filepath.Join(t.TempDir(), "elephant.db"), loc)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = store.Close() })
	if err := store.Migrate(); err != nil {
		t.Fatal(err)
	}
	// Feed sync tests fetch httptest servers on loopback. The production
	// client rejects those addresses, so tests install a plain client.
	return httptest.NewServer(NewOptions(store, Options{
		Token:      token,
		HTTPClient: &http.Client{Timeout: 15 * time.Second},
	})), store
}

func do(t *testing.T, server *httptest.Server, method, path, token string, body any) *http.Response {
	t.Helper()
	var buf bytes.Buffer
	if body != nil {
		if err := json.NewEncoder(&buf).Encode(body); err != nil {
			t.Fatal(err)
		}
	}
	req, err := http.NewRequest(method, server.URL+path, &buf)
	if err != nil {
		t.Fatal(err)
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	return res
}

func decode(t *testing.T, res *http.Response, dest any) {
	t.Helper()
	defer res.Body.Close()
	if err := json.NewDecoder(res.Body).Decode(dest); err != nil {
		t.Fatal(err)
	}
}

func TestMigrationsIngestAndState(t *testing.T) {
	server, store := newServer(t, "")
	defer server.Close()

	res := do(t, server, http.MethodPost, "/v1/sources", "", map[string]any{
		"id": "src_papers", "name": "ML Digest Papers", "sourceType": "papers", "folder": "Papers",
	})
	if res.StatusCode != http.StatusCreated {
		t.Fatalf("source %d", res.StatusCode)
	}
	res.Body.Close()
	res = do(t, server, http.MethodPost, "/v1/sources", "", map[string]any{
		"id": "src_pod", "name": "Latent Space", "sourceType": "podcast", "folder": "Podcasts",
	})
	res.Body.Close()

	body := map[string]any{
		"sourceId": "src_papers", "externalId": "2511.18421",
		"canonicalUrl": "https://arxiv.org/abs/2511.18421",
		"title":        "Tactile World Models",
		"author":       "Voss",
		"publishedAt":  "2026-11-26T07:30:00Z",
		"metadata": map[string]any{
			"kind": "paper", "authors": []string{"Voss"}, "affiliations": []string{"Stanford, Hazy Research"},
			"abstract": "Robots that only predict pixels fail at the moment of contact. We train a world model on synchronized vision.",
		},
		"initialState": map[string]any{"inLater": true},
	}
	res = do(t, server, http.MethodPost, "/v1/ingest", "", body)
	var ingested struct {
		Items []model.Item `json:"items"`
	}
	decode(t, res, &ingested)
	if res.StatusCode != http.StatusOK || len(ingested.Items) != 1 {
		t.Fatalf("ingest status %d items %d", res.StatusCode, len(ingested.Items))
	}
	item := ingested.Items[0]
	if item.PublishedDay != "2026-11-25" {
		t.Fatalf("published day %s", item.PublishedDay)
	}
	if item.Excerpt == "" || len(item.Excerpt) > 180 {
		t.Fatalf("excerpt %q", item.Excerpt)
	}
	_, _, state, _, err := store.GetItem(item.ID)
	if err != nil || !state.InLater || state.ReadAt != nil || state.ReadProgress != 0 {
		t.Fatalf("state %+v %v", state, err)
	}

	body["title"] = "Tactile World Models revised"
	delete(body, "initialState")
	res = do(t, server, http.MethodPost, "/v1/ingest", "", body)
	decode(t, res, &ingested)
	if ingested.Items[0].ID != item.ID || ingested.Items[0].Title != "Tactile World Models revised" {
		t.Fatalf("dedup external %+v", ingested.Items[0])
	}
	_, _, state, _, _ = store.GetItem(item.ID)
	if !state.InLater {
		t.Fatal("reingest clobbered later")
	}

	res = do(t, server, http.MethodPost, "/v1/ingest", "", map[string]any{
		"sourceId": "src_pod", "externalId": "other",
		"canonicalUrl": "https://arxiv.org/abs/2511.18421",
		"title":        "Same URL",
		"publishedAt":  "2026-11-26T18:00:00Z",
	})
	decode(t, res, &ingested)
	if ingested.Items[0].ID == item.ID || ingested.Items[0].SourceID != "src_pod" {
		t.Fatalf("canonical url collapsed across sources: %+v", ingested.Items[0])
	}
	res = do(t, server, http.MethodPost, "/v1/ingest", "", map[string]any{
		"sourceId": "src_papers", "externalId": "2511.18421-b",
		"canonicalUrl": "https://arxiv.org/abs/2511.18421",
		"title":        "Digest copy",
		"publishedAt":  "2026-11-26T19:00:00Z",
	})
	decode(t, res, &ingested)
	if res.StatusCode != http.StatusOK || ingested.Items[0].ID == item.ID || ingested.Items[0].SourceID != "src_papers" {
		t.Fatalf("same-source external id collapsed: status %d %+v", res.StatusCode, ingested.Items[0])
	}

	res = do(t, server, http.MethodPost, "/v1/ingest", "", map[string]any{
		"canonicalUrl": "https://www.inkandswitch.com/essay/local-first/",
		"title":        "Local-first software",
		"initialState": map[string]any{"readAt": "2026-11-25T18:12:00Z"},
	})
	decode(t, res, &ingested)
	if ingested.Items[0].SourceID == "" {
		t.Fatal("manual source missing")
	}
	_, _, state, _, _ = store.GetItem(ingested.Items[0].ID)
	if state.ReadAt == nil || *state.ReadAt == "" || state.InLater {
		t.Fatalf("extension read %+v", state)
	}

	res = do(t, server, http.MethodPatch, "/v1/items/"+item.ID+"/state", "", map[string]any{"readProgress": 0.35})
	var patched model.UserItemState
	decode(t, res, &patched)
	if patched.ReadProgress != 0.35 || !patched.InLater || patched.ReadAt != nil {
		t.Fatalf("progress %+v", patched)
	}
	res = do(t, server, http.MethodPatch, "/v1/items/"+item.ID+"/state", "", map[string]any{"inLater": false})
	decode(t, res, &patched)
	if patched.InLater || patched.SavedAt != nil || patched.ReadAt != nil || patched.ReadProgress != 0.35 {
		t.Fatalf("remove %+v", patched)
	}
	res = do(t, server, http.MethodPatch, "/v1/items/"+item.ID+"/state", "", map[string]any{"readAt": "2026-11-26T20:00:00Z"})
	decode(t, res, &patched)
	if patched.ReadAt == nil {
		t.Fatal("mark read")
	}
	res = do(t, server, http.MethodGet, "/v1/later", "", nil)
	var later struct {
		Items []model.ItemRow `json:"items"`
	}
	decode(t, res, &later)
	for _, row := range later.Items {
		if row.Item.ID == item.ID {
			t.Fatal("read item stayed in later")
		}
	}
	res = do(t, server, http.MethodGet, "/v1/read", "", nil)
	var read struct {
		Items []model.ItemRow `json:"items"`
	}
	decode(t, res, &read)
	if len(read.Items) < 2 {
		t.Fatalf("read %d", len(read.Items))
	}
}

func TestFeedCalendarAndSearch(t *testing.T) {
	server, _ := newServer(t, "secret")
	defer server.Close()
	health := do(t, server, http.MethodGet, "/v1/health", "", nil)
	if health.StatusCode != http.StatusOK {
		t.Fatalf("health %d", health.StatusCode)
	}
	health.Body.Close()
	denied := do(t, server, http.MethodGet, "/v1/feed", "", nil)
	if denied.StatusCode != http.StatusUnauthorized {
		t.Fatalf("auth %d", denied.StatusCode)
	}
	denied.Body.Close()

	auth := "secret"
	for _, source := range []map[string]any{
		{"id": "src_papers", "name": "Papers", "sourceType": "papers", "folder": "Papers"},
		{"id": "src_pod", "name": "Show", "sourceType": "podcast", "folder": "Podcasts"},
	} {
		res := do(t, server, http.MethodPost, "/v1/sources", auth, source)
		res.Body.Close()
	}
	papers := []map[string]any{
		{"sourceId": "src_papers", "externalId": "a", "canonicalUrl": "https://example.com/a", "title": "Friction cones", "publishedAt": "2026-11-26T18:00:00Z", "plainText": "A friction cone stays inside the planner.", "metadata": map[string]any{"kind": "paper", "affiliations": []string{"Stanford, Hazy Research"}, "discussionQuotes": []any{map[string]any{"speaker": "Lena Voss", "text": "The plan and the safety check cannot disagree."}}}},
		{"sourceId": "src_papers", "externalId": "b", "canonicalUrl": "https://example.com/b", "title": "Second paper", "publishedAt": "2026-11-26T20:00:00Z", "plainText": "Quiet follow up."},
		{"sourceId": "src_pod", "externalId": "c", "canonicalUrl": "https://example.com/c", "title": "Podcast hour", "publishedAt": "2026-11-24T18:00:00Z", "plainText": "A conversation about contact."},
	}
	res := do(t, server, http.MethodPost, "/v1/ingest", auth, map[string]any{"items": papers})
	if res.StatusCode != http.StatusOK {
		t.Fatalf("batch %d", res.StatusCode)
	}
	var ingested struct {
		Items []model.Item `json:"items"`
	}
	decode(t, res, &ingested)

	res = do(t, server, http.MethodGet, "/v1/feed?sourceId=src_papers", auth, nil)
	var feed model.Feed
	decode(t, res, &feed)
	if feed.Day != "2026-11-26" || len(feed.Items) != 2 || feed.Counts["2026-11-26"] != 2 || feed.Counts["2026-11-24"] != 0 {
		t.Fatalf("papers feed %+v", feed)
	}
	res = do(t, server, http.MethodGet, "/v1/feed?day=2026-11-24&sourceId=src_papers", auth, nil)
	decode(t, res, &feed)
	if feed.Day != "2026-11-24" || len(feed.Items) != 0 || feed.NextDay == nil || *feed.NextDay != "2026-11-26" {
		t.Fatalf("empty paper day %+v", feed)
	}

	paper := ingested.Items[0]
	res = do(t, server, http.MethodGet, "/v1/read?q=friction&scope=all", auth, nil)
	var unread struct {
		Items []model.ItemRow `json:"items"`
	}
	decode(t, res, &unread)
	if len(unread.Items) != 1 || unread.Items[0].Item.ID != paper.ID || unread.Items[0].State.ReadAt != nil {
		t.Fatalf("unread search %+v", unread.Items)
	}
	res = do(t, server, http.MethodGet, "/v1/read?q=friction", auth, nil)
	decode(t, res, &unread)
	if len(unread.Items) != 0 {
		t.Fatalf("default search returned an unread item %+v", unread.Items)
	}
	res = do(t, server, http.MethodPost, "/v1/items/read", auth, map[string]any{"ids": []string{paper.ID, "item_missing"}, "readAt": "2026-11-27T01:00:00Z"})
	var bulk struct {
		States map[string]model.UserItemState `json:"states"`
	}
	decode(t, res, &bulk)
	if len(bulk.States) != 1 || bulk.States[paper.ID].ReadAt == nil {
		t.Fatalf("mark read %+v", bulk.States)
	}
	res = do(t, server, http.MethodPost, "/v1/items/"+paper.ID+"/highlights", auth, map[string]any{
		"id": "hl1", "quote": "friction cone", "prefix": "A ", "suffix": " stays", "note": "pencil mark in the margin", "color": "sage",
	})
	if res.StatusCode != http.StatusCreated {
		t.Fatalf("highlight %d", res.StatusCode)
	}
	res.Body.Close()

	res = do(t, server, http.MethodGet, "/v1/read?q=Hazy", auth, nil)
	var read struct {
		Items []model.ItemRow `json:"items"`
	}
	decode(t, res, &read)
	if len(read.Items) != 1 || read.Items[0].Item.ID != paper.ID {
		t.Fatalf("affiliation search %+v", read.Items)
	}
	res = do(t, server, http.MethodGet, "/v1/read?q=disagree", auth, nil)
	decode(t, res, &read)
	if len(read.Items) != 1 {
		t.Fatalf("quote search %d", len(read.Items))
	}
	res = do(t, server, http.MethodGet, "/v1/read?q=pencil", auth, nil)
	decode(t, res, &read)
	if len(read.Items) != 1 || read.Items[0].HighlightCount != 1 {
		t.Fatalf("note search %+v", read.Items)
	}
	res = do(t, server, http.MethodPatch, "/v1/highlights/hl1", auth, map[string]any{"note": "replaced margin note"})
	res.Body.Close()
	res = do(t, server, http.MethodGet, "/v1/read?q=pencil", auth, nil)
	decode(t, res, &read)
	if len(read.Items) != 0 {
		t.Fatal("stale highlight still matched")
	}
	res = do(t, server, http.MethodGet, "/v1/read?q=replaced", auth, nil)
	decode(t, res, &read)
	if len(read.Items) != 1 {
		t.Fatal("updated note missing")
	}
	res = do(t, server, http.MethodDelete, "/v1/highlights/hl1", auth, nil)
	if res.StatusCode != http.StatusNoContent {
		t.Fatalf("delete %d", res.StatusCode)
	}
	res.Body.Close()
	res = do(t, server, http.MethodGet, "/v1/read?q=replaced", auth, nil)
	decode(t, res, &read)
	if len(read.Items) != 0 {
		t.Fatal("deleted highlight still matched")
	}
	res = do(t, server, http.MethodGet, "/v1/items/"+paper.ID, auth, nil)
	var detail struct {
		Highlights []model.Highlight `json:"highlights"`
	}
	decode(t, res, &detail)
	if len(detail.Highlights) != 0 {
		t.Fatal("highlight remained")
	}
}

func TestPreferencesAndInbound(t *testing.T) {
	server, _ := newServer(t, "")
	defer server.Close()
	res := do(t, server, http.MethodGet, "/v1/preferences", "", nil)
	var prefs model.Preferences
	decode(t, res, &prefs)
	if prefs.Theme != "warm" || prefs.Align != "left" || prefs.ColumnWidth != "standard" {
		t.Fatalf("defaults %+v", prefs)
	}
	res = do(t, server, http.MethodPatch, "/v1/preferences", "", map[string]any{"theme": "dark", "columnWidth": "cozy", "align": "center"})
	decode(t, res, &prefs)
	if prefs.Theme != "dark" || prefs.ColumnWidth != "cozy" || prefs.Align != "center" {
		t.Fatalf("patched %+v", prefs)
	}
	res = do(t, server, http.MethodPatch, "/v1/preferences", "", map[string]any{"letterSpacing": 0.5})
	decode(t, res, &prefs)
	if math.Abs(prefs.LetterSpacing-0.08) > 1e-9 || prefs.Theme != "dark" {
		t.Fatalf("letter spacing clamped %+v", prefs)
	}
	res = do(t, server, http.MethodPost, "/v1/sources", "", map[string]any{
		"name": "Import AI", "sourceType": "newsletter", "folder": "Newsletters",
	})
	var source model.Source
	decode(t, res, &source)
	if source.EmailAlias == "" {
		t.Fatal("alias missing")
	}
	res = do(t, server, http.MethodPost, "/v1/inbound/email", "", map[string]any{
		"to":         "Import <" + source.EmailAlias + ">",
		"from":       "editor@importai.example",
		"subject":    "Tactile models",
		"html":       `<article><p>Touch carries the state. <a href="https://example.com/p">Paper</a></p></article>`,
		"receivedAt": "2026-11-25T14:00:00Z",
	})
	var inbound struct {
		Item    model.Item `json:"item"`
		Created bool       `json:"created"`
	}
	decode(t, res, &inbound)
	if !inbound.Created || inbound.Item.SourceID != source.ID || !bytes.Contains([]byte(inbound.Item.ContentMarkdown), []byte("Paper")) {
		t.Fatalf("inbound %+v", inbound.Item)
	}
	res = do(t, server, http.MethodPost, "/v1/inbound/email", "", map[string]any{
		"to": source.EmailAlias, "from": "editor@importai.example", "subject": "Tactile models",
		"text": "Touch carries the state.", "receivedAt": "2026-11-25T14:00:00Z",
	})
	decode(t, res, &inbound)
	if inbound.Created {
		t.Fatal("email was not deduped")
	}
	res = do(t, server, http.MethodPost, "/v1/inbound/email", "", map[string]any{"to": "missing@example.com", "subject": "Nope"})
	if res.StatusCode != http.StatusNotFound {
		t.Fatalf("unknown alias %d", res.StatusCode)
	}
	res.Body.Close()
}

func TestSyncRSS(t *testing.T) {
	feed := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`<?xml version="1.0"?><rss version="2.0"><channel><item>
			<title>Latency budget</title><link>https://harbor.example/latency</link><guid>lat-1</guid>
			<pubDate>Tue, 24 Nov 2026 10:00:00 +0000</pubDate>
			<description>The gap between intending to read and seeing the sentence.</description>
		</item></channel></rss>`))
	}))
	defer feed.Close()
	server, store := newServer(t, "")
	defer server.Close()
	res := do(t, server, http.MethodPost, "/v1/sources", "", map[string]any{
		"id": "src_harbor", "name": "Harbor", "sourceType": "rss", "folder": "Blogs", "feedUrl": feed.URL,
	})
	res.Body.Close()
	res = do(t, server, http.MethodPost, "/v1/sources/src_harbor/sync", "", nil)
	var synced struct {
		ItemsAdded int      `json:"itemsAdded"`
		Failed     int      `json:"failed"`
		Errors     []string `json:"errors"`
	}
	decode(t, res, &synced)
	if res.StatusCode != http.StatusOK || synced.ItemsAdded != 1 || synced.Failed != 0 || len(synced.Errors) != 0 {
		t.Fatalf("sync %+v status %d", synced, res.StatusCode)
	}
	rows, err := store.DayItems("2026-11-24", "", "src_harbor")
	if err != nil || len(rows) != 1 || rows[0].Item.Title != "Latency budget" || rows[0].Item.Author != "Harbor" {
		t.Fatalf("synced %+v %v", rows, err)
	}
}

func TestConcurrentSyncNotModified(t *testing.T) {
	var inflight atomic.Int32
	var maxInflight atomic.Int32
	feed := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		current := inflight.Add(1)
		for {
			seen := maxInflight.Load()
			if current <= seen || maxInflight.CompareAndSwap(seen, current) {
				break
			}
		}
		time.Sleep(40 * time.Millisecond)
		inflight.Add(-1)
		if strings.HasSuffix(r.URL.Path, "/dead") {
			http.Error(w, "nope", http.StatusInternalServerError)
			return
		}
		w.Header().Set("ETag", `"feed"`)
		if r.Header.Get("If-None-Match") == `"feed"` {
			w.WriteHeader(http.StatusNotModified)
			return
		}
		_, _ = w.Write([]byte(`<?xml version="1.0"?><rss version="2.0"><channel><item>
			<title>` + r.URL.Path + `</title><link>https://example.com` + r.URL.Path + `</link>
			<guid>` + r.URL.Path + `</guid>
			<pubDate>Tue, 24 Nov 2026 18:00:00 +0000</pubDate>
			<description>Hello</description>
		</item></channel></rss>`))
	}))
	defer feed.Close()
	server, store := newServer(t, "")
	defer server.Close()
	for _, id := range []string{"a", "b", "c", "dead"} {
		path := "/" + id
		if id == "dead" {
			path = "/dead"
		}
		res := do(t, server, http.MethodPost, "/v1/sources", "", map[string]any{
			"id": "src_" + id, "name": id, "sourceType": "rss", "folder": "Blogs", "feedUrl": feed.URL + path,
		})
		res.Body.Close()
	}
	res := do(t, server, http.MethodPost, "/v1/sync", "", nil)
	if res.StatusCode != http.StatusAccepted {
		t.Fatalf("sync status %d", res.StatusCode)
	}
	res.Body.Close()
	first := waitSync(t, server)
	if first.Running || first.Completed != 3 || first.Failed != 1 || first.Total != 4 || maxInflight.Load() < 2 || maxInflight.Load() > 2 {
		t.Fatalf("first %+v inflight %d", first, maxInflight.Load())
	}
	res = do(t, server, http.MethodPost, "/v1/sync", "", nil)
	if res.StatusCode != http.StatusAccepted {
		t.Fatalf("second status %d", res.StatusCode)
	}
	res.Body.Close()
	second := waitSync(t, server)
	if second.Running || second.Completed != 3 || second.Failed != 1 || second.Total != 4 {
		t.Fatalf("second %+v", second)
	}
	sources, err := store.ListSources()
	if err != nil {
		t.Fatal(err)
	}
	notModified, errored := 0, 0
	for _, source := range sources {
		switch source.LastStatus {
		case "not_modified":
			notModified++
			if source.LastError != "" {
				t.Fatalf("cleared error missing on %s: %q", source.Name, source.LastError)
			}
		case "error":
			errored++
			if source.LastError == "" {
				t.Fatalf("missing last error on %s", source.Name)
			}
		}
	}
	if notModified != 3 || errored != 1 {
		t.Fatalf("statuses %+v", sources)
	}
}

func waitSync(t *testing.T, server *httptest.Server) struct {
	Running    bool     `json:"running"`
	StartedAt  *string  `json:"startedAt"`
	FinishedAt *string  `json:"finishedAt"`
	Total      int      `json:"total"`
	Completed  int      `json:"completed"`
	Failed     int      `json:"failed"`
	Errors     []string `json:"errors"`
} {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	var status struct {
		Running    bool     `json:"running"`
		StartedAt  *string  `json:"startedAt"`
		FinishedAt *string  `json:"finishedAt"`
		Total      int      `json:"total"`
		Completed  int      `json:"completed"`
		Failed     int      `json:"failed"`
		Errors     []string `json:"errors"`
	}
	for time.Now().Before(deadline) {
		res := do(t, server, http.MethodGet, "/v1/sync/status", "", nil)
		decode(t, res, &status)
		if status.StartedAt != nil && !status.Running {
			return status
		}
		time.Sleep(15 * time.Millisecond)
	}
	t.Fatalf("sync did not finish: %+v", status)
	return status
}

func TestIngestReplaceScopeDeletesOrphans(t *testing.T) {
	server, store := newServer(t, "")
	defer server.Close()
	for _, source := range []map[string]any{
		{"id": "src_papers", "name": "Papers", "sourceType": "papers", "folder": "Papers"},
		{"id": "src_hn", "name": "HN", "sourceType": "hn", "folder": "HN"},
	} {
		res := do(t, server, http.MethodPost, "/v1/sources", "", source)
		res.Body.Close()
	}

	seed := []map[string]any{
		{"sourceId": "src_papers", "externalId": "mldigest:2026-11-27:papers:finedex", "canonicalUrl": "https://arxiv.org/abs/2511.1", "title": "FineDex", "publishedAt": "2026-11-27T22:00:00Z", "initialState": map[string]any{"inLater": true}},
		{"sourceId": "src_papers", "externalId": "mldigest:2026-11-27:papers:2511.1", "canonicalUrl": "https://arxiv.org/abs/2511.1", "title": "FineDex", "publishedAt": "2026-11-27T22:00:00Z"},
		{"sourceId": "src_papers", "externalId": "mldigest:2026-11-26:papers:other", "canonicalUrl": "https://example.com/other", "title": "Other day", "publishedAt": "2026-11-26T22:00:00Z"},
		{"sourceId": "src_hn", "externalId": "hn-99", "canonicalUrl": "https://example.com/hn", "title": "HN stay", "publishedAt": "2026-11-27T22:00:00Z"},
	}
	res := do(t, server, http.MethodPost, "/v1/ingest", "", map[string]any{"items": seed})
	var ingested struct {
		Items   []model.Item `json:"items"`
		Deleted int          `json:"deleted"`
	}
	decode(t, res, &ingested)
	if res.StatusCode != http.StatusOK || len(ingested.Items) != 4 {
		t.Fatalf("seed status %d items %d", res.StatusCode, len(ingested.Items))
	}
	var keepID, orphanID, otherID, hnID string
	for _, item := range ingested.Items {
		switch item.ExternalID {
		case "mldigest:2026-11-27:papers:finedex":
			keepID = item.ID
		case "mldigest:2026-11-27:papers:2511.1":
			orphanID = item.ID
		case "mldigest:2026-11-26:papers:other":
			otherID = item.ID
		case "hn-99":
			hnID = item.ID
		}
	}

	bad := do(t, server, http.MethodPost, "/v1/ingest", "", map[string]any{
		"replaceScope": map[string]any{"externalIdPrefix": "mldigest:"},
		"items":        []map[string]any{{"sourceId": "src_papers", "externalId": "mldigest:2026-11-27:papers:finedex", "canonicalUrl": "https://arxiv.org/abs/2511.1", "title": "FineDex", "publishedAt": "2026-11-27T22:00:00Z"}},
	})
	if bad.StatusCode != http.StatusBadRequest {
		t.Fatalf("wide scope status %d", bad.StatusCode)
	}
	bad.Body.Close()

	res = do(t, server, http.MethodPost, "/v1/ingest", "", map[string]any{
		"replaceScope": map[string]any{"externalIdPrefix": "mldigest:2026-11-27:"},
		"items": []map[string]any{
			{"sourceId": "src_papers", "externalId": "mldigest:2026-11-27:papers:finedex", "canonicalUrl": "https://arxiv.org/abs/2511.1", "title": "FineDex revised", "publishedAt": "2026-11-27T22:00:00Z"},
		},
	})
	decode(t, res, &ingested)
	if res.StatusCode != http.StatusOK || ingested.Deleted != 1 || len(ingested.Items) != 1 || ingested.Items[0].ID != keepID {
		t.Fatalf("replace status %d deleted %d items %+v", res.StatusCode, ingested.Deleted, ingested.Items)
	}
	if ingested.Items[0].Title != "FineDex revised" {
		t.Fatalf("title %q", ingested.Items[0].Title)
	}
	if _, _, _, _, err := store.GetItem(orphanID); !errors.Is(err, db.ErrNotFound) {
		t.Fatalf("orphan still present: %v", err)
	}
	_, _, state, _, err := store.GetItem(keepID)
	if err != nil || !state.InLater {
		t.Fatalf("kept later state %+v %v", state, err)
	}
	if _, _, _, _, err := store.GetItem(otherID); err != nil {
		t.Fatalf("other day gone: %v", err)
	}
	if _, _, _, _, err := store.GetItem(hnID); err != nil {
		t.Fatalf("hn gone: %v", err)
	}
}

func TestFoldersAndInboxFeed(t *testing.T) {
	server, _ := newServer(t, "secret")
	defer server.Close()
	auth := "secret"
	res := do(t, server, http.MethodGet, "/v1/folders", auth, nil)
	var listed struct {
		Folders []model.Folder `json:"folders"`
	}
	decode(t, res, &listed)
	if len(listed.Folders) != 1 || listed.Folders[0].ID != db.InboxID || !listed.Folders[0].IsInbox {
		t.Fatalf("folders %+v", listed.Folders)
	}

	res = do(t, server, http.MethodPost, "/v1/sources", auth, map[string]any{"id": "src_blog", "name": "Blog", "sourceType": "rss", "folder": "RSS"})
	res.Body.Close()
	res = do(t, server, http.MethodPost, "/v1/ingest", auth, map[string]any{"items": []map[string]any{
		{"sourceId": "src_blog", "externalId": "a", "canonicalUrl": "https://example.com/a", "title": "A post", "publishedAt": "2026-12-17T18:00:00Z", "contentMarkdown": "Long **body**"},
	}})
	res.Body.Close()

	res = do(t, server, http.MethodGet, "/v1/feed?folder="+db.InboxID, auth, nil)
	var feed model.Feed
	decode(t, res, &feed)
	if feed.Day != "2026-12-17" || len(feed.Items) != 1 || feed.Counts["2026-12-17"] != 1 {
		t.Fatalf("inbox feed %+v", feed)
	}
	if feed.Items[0].Item.ContentMarkdown != "" {
		t.Fatal("feed row carries the article body")
	}
	res = do(t, server, http.MethodGet, "/v1/feed?folder=fld_missing", auth, nil)
	res.Body.Close()
	if res.StatusCode != http.StatusNotFound {
		t.Fatalf("unknown folder %d", res.StatusCode)
	}
}

func TestFolderEndpointsAndFeedETag(t *testing.T) {
	server, _ := newServer(t, "secret")
	defer server.Close()
	auth := "secret"
	res := do(t, server, http.MethodPost, "/v1/folders", auth, map[string]any{"name": "Reading"})
	var folder model.Folder
	decode(t, res, &folder)
	if folder.ID == "" || folder.Name != "Reading" {
		t.Fatalf("created %+v", folder)
	}
	res = do(t, server, http.MethodPost, "/v1/sources", auth, map[string]any{"id": "src_blog", "name": "Blog", "sourceType": "rss", "folder": "RSS"})
	res.Body.Close()
	res = do(t, server, http.MethodPut, "/v1/folders/"+folder.ID+"/rules", auth, map[string]any{"rules": []map[string]any{
		{"match": "source", "value": "src_blog", "capCount": 1, "capPeriod": "day"},
	}})
	var rules struct {
		Rules []model.FolderRule `json:"rules"`
	}
	decode(t, res, &rules)
	if len(rules.Rules) != 1 || rules.Rules[0].CapCount == nil || *rules.Rules[0].CapCount != 1 {
		t.Fatalf("rules %+v", rules)
	}
	res = do(t, server, http.MethodPut, "/v1/folders/"+folder.ID+"/rules", auth, map[string]any{"rules": []map[string]any{{"match": "source", "value": "src_missing"}}})
	res.Body.Close()
	if res.StatusCode != http.StatusBadRequest {
		t.Fatalf("bad rule %d", res.StatusCode)
	}

	// Items sent by the API are capped right away: one of two gets in today.
	today := time.Now().In(mustLoc(t)).Format("2006-01-02")
	res = do(t, server, http.MethodPost, "/v1/ingest", auth, map[string]any{"items": []map[string]any{
		{"sourceId": "src_blog", "externalId": "a", "canonicalUrl": "https://example.com/a", "title": "A", "publishedAt": time.Now().UTC().Format(time.RFC3339)},
		{"sourceId": "src_blog", "externalId": "b", "canonicalUrl": "https://example.com/b", "title": "B", "publishedAt": time.Now().UTC().Format(time.RFC3339)},
	}})
	res.Body.Close()
	res = do(t, server, http.MethodGet, "/v1/feed?folder="+folder.ID+"&day="+today, auth, nil)
	etag := res.Header.Get("ETag")
	var feed model.Feed
	decode(t, res, &feed)
	if len(feed.Items) != 1 || etag == "" {
		t.Fatalf("capped feed %d items, etag %q", len(feed.Items), etag)
	}
	req, _ := http.NewRequest(http.MethodGet, server.URL+"/v1/feed?folder="+folder.ID+"&day="+today, nil)
	req.Header.Set("Authorization", "Bearer "+auth)
	req.Header.Set("If-None-Match", etag)
	again, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	again.Body.Close()
	if again.StatusCode != http.StatusNotModified {
		t.Fatalf("revalidate %d", again.StatusCode)
	}

	res = do(t, server, http.MethodPost, "/v1/folders/"+folder.ID+"/seen", auth, map[string]any{"ids": []string{feed.Items[0].Item.ID}})
	res.Body.Close()
	if res.StatusCode != http.StatusNoContent {
		t.Fatalf("seen %d", res.StatusCode)
	}
	res = do(t, server, http.MethodPost, "/v1/folders/"+folder.ID+"/preview", auth, map[string]any{"rules": []map[string]any{{"match": "type", "value": "rss"}}})
	var preview struct {
		Days map[string]int `json:"days"`
	}
	decode(t, res, &preview)
	if len(preview.Days) != 14 {
		t.Fatalf("preview %+v", preview)
	}
	res = do(t, server, http.MethodPatch, "/v1/folders/"+folder.ID, auth, map[string]any{"name": "Reading list"})
	decode(t, res, &folder)
	if folder.Name != "Reading list" {
		t.Fatalf("rename %+v", folder)
	}
	res = do(t, server, http.MethodDelete, "/v1/folders/"+db.InboxID, auth, nil)
	res.Body.Close()
	if res.StatusCode != http.StatusConflict {
		t.Fatalf("delete inbox %d", res.StatusCode)
	}
	res = do(t, server, http.MethodDelete, "/v1/folders/"+folder.ID, auth, nil)
	res.Body.Close()
	if res.StatusCode != http.StatusNoContent {
		t.Fatalf("delete %d", res.StatusCode)
	}
}

func mustLoc(t *testing.T) *time.Location {
	t.Helper()
	loc, err := time.LoadLocation("America/Los_Angeles")
	if err != nil {
		t.Fatal(err)
	}
	return loc
}

func TestWriteJSONCachedRevalidates(t *testing.T) {
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		writeJSONCached(w, r, map[string]int{"n": 1})
	})
	rec := httptest.NewRecorder()
	handler(rec, httptest.NewRequest(http.MethodGet, "/", nil))
	etag := rec.Header().Get("ETag")
	if rec.Code != http.StatusOK || etag == "" || rec.Header().Get("Content-Type") != "application/json" || rec.Body.String() != "{\"n\":1}\n" {
		t.Fatalf("first: %d %q %q", rec.Code, etag, rec.Body.String())
	}
	req := httptest.NewRequest(http.MethodGet, "/", nil)
	req.Header.Set("If-None-Match", etag)
	rec = httptest.NewRecorder()
	handler(rec, req)
	if rec.Code != http.StatusNotModified || rec.Body.Len() != 0 {
		t.Fatalf("revalidate: %d %q", rec.Code, rec.Body.String())
	}
}

func TestListHighlights(t *testing.T) {
	server, store := newServer(t, "secret")
	defer server.Close()
	src, err := store.EnsureManualSource()
	if err != nil {
		t.Fatal(err)
	}
	item, err := store.InsertItem(db.ItemWrite{
		ID: "item_h", SourceID: src.ID, ExternalID: "h", CanonicalURL: "https://example.com/h",
		Title: "Highlighted", PublishedAt: "2026-12-01T10:00:00Z", PublishedDay: "2026-12-01",
		OpenMode: "reader", ActionURL: "https://example.com/h", PlainText: "one two three", Metadata: []byte(`{"kind":"generic"}`),
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := store.AddHighlight(model.Highlight{ID: "h1", ItemID: item.ID, Quote: "two", Color: "sage"}); err != nil {
		t.Fatal(err)
	}
	var body struct {
		Groups []model.HighlightGroup `json:"groups"`
	}
	res := do(t, server, http.MethodGet, "/v1/highlights?color=sage", "secret", nil)
	if res.StatusCode != http.StatusOK {
		t.Fatalf("status %d", res.StatusCode)
	}
	decode(t, res, &body)
	if len(body.Groups) != 1 || body.Groups[0].Item.Title != "Highlighted" || len(body.Groups[0].Highlights) != 1 {
		t.Fatalf("groups %+v", body.Groups)
	}
	res = do(t, server, http.MethodGet, "/v1/highlights?color=amber", "secret", nil)
	decode(t, res, &body)
	if len(body.Groups) != 0 {
		t.Fatalf("amber %+v", body.Groups)
	}
	if res := do(t, server, http.MethodGet, "/v1/highlights?color=teal", "secret", nil); res.StatusCode != http.StatusBadRequest {
		t.Fatalf("bad color status %d", res.StatusCode)
	}
}
