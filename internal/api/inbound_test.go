package api

import (
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"elephant/internal/db"
	"elephant/internal/model"
)

// email is a message in CloudMailin's JSON (Normalized) format.
func email(from, subject, id, html string) map[string]any {
	return map[string]any{
		"headers": map[string]any{
			"received":   []string{"by mx.example", "by localhost"},
			"from":       from,
			"to":         "abc123@cloudmailin.net",
			"subject":    subject,
			"message_id": id,
			"date":       "Wed, 25 Nov 2026 06:00:00 -0800",
		},
		"envelope": map[string]any{"to": "abc123@cloudmailin.net", "from": "bounce+77@mail.example"},
		"plain":    "Plain copy.",
		"html":     html,
	}
}

type inboundReply struct {
	Item    model.Item `json:"item"`
	Created bool       `json:"created"`
}

func TestInboundFilesBySender(t *testing.T) {
	server, store := newServer(t, "")
	defer server.Close()
	post := func(body map[string]any) inboundReply {
		t.Helper()
		res := do(t, server, http.MethodPost, inboundPath, "", body)
		if res.StatusCode != http.StatusOK {
			t.Fatalf("status %d", res.StatusCode)
		}
		var reply inboundReply
		decode(t, res, &reply)
		return reply
	}
	letter := `<article><p>Touch carries the state. <a href="https://example.com/p">Paper</a></p></article>`
	first := post(email(`"Semafor Flagship" <Flagship@semafor.example>`, "One", "<1@x>", letter))
	if !first.Created || first.Item.Title != "One" || first.Item.Author != "Semafor Flagship" || !strings.Contains(first.Item.ContentMarkdown, "https://example.com/p") {
		t.Fatalf("first %+v", first)
	}
	if first.Item.PublishedAt != "2026-11-25T14:00:00Z" {
		t.Fatalf("published %s", first.Item.PublishedAt)
	}
	if again := post(email("Semafor Flagship <flagship@semafor.example>", "One", "<1@x>", letter)); again.Created {
		t.Fatal("redelivery was not deduped")
	}
	if second := post(email("Flagship Team <flagship@semafor.example>", "Two", "<2@x>", letter)); second.Item.SourceID != first.Item.SourceID {
		t.Fatal("same sender got another source")
	}
	if other := post(email("tech@semafor.example", "Three", "<3@x>", letter)); other.Item.SourceID == first.Item.SourceID {
		t.Fatal("another sender shared the source")
	}
	source, err := store.GetSource(first.Item.SourceID)
	if err != nil || source.Name != "Semafor Flagship" || source.SourceType != "newsletter" || source.EmailAlias != "flagship@semafor.example" {
		t.Fatalf("source %+v %v", source, err)
	}

	// A newsletter added by hand takes the mail of a sender by its name.
	res := do(t, server, http.MethodPost, "/v1/sources", "", map[string]any{"name": "The Batch", "sourceType": "newsletter", "folder": "Newsletters"})
	var batch model.Source
	decode(t, res, &batch)
	if got := post(email("The Batch <batch@dl.example>", "Four", "<4@x>", letter)); got.Item.SourceID != batch.ID {
		t.Fatalf("filed under %s", got.Item.SourceID)
	}

	// A paused source accepts mail without keeping it, so nothing bounces.
	off := false
	if _, err := store.PatchSource(batch.ID, db.SourcePatch{Enabled: &off}); err != nil {
		t.Fatal(err)
	}
	res = do(t, server, http.MethodPost, inboundPath, "", email("The Batch <batch@dl.example>", "Five", "<5@x>", letter))
	res.Body.Close()
	if res.StatusCode != http.StatusNoContent {
		t.Fatalf("paused %d", res.StatusCode)
	}
	res = do(t, server, http.MethodPost, inboundPath, "", email("", "Six", "<6@x>", letter))
	res.Body.Close()
	if res.StatusCode != http.StatusBadRequest {
		t.Fatalf("no sender %d", res.StatusCode)
	}
}

// The link in a confirmation email is the whole point of it.
func TestInboundKeepsConfirmLink(t *testing.T) {
	server, _ := newServer(t, "")
	defer server.Close()
	button := `<html><head><style>.b{color:red}</style></head><body><table width="100%"><tr><td align="center"><table width="600"><tr><td><img src="https://cdn.example/logo.png"></td></tr><tr><td><h1>Confirm your subscription</h1><p>Tap below to finish.</p></td></tr><tr><td><table><tr><td bgcolor="#000"><a href="https://news.example/confirm?t=1" style="color:#fff">Confirm</a></td></tr></table></td></tr><tr><td><p>If you did not ask for this, ignore it.</p></td></tr></table></td></tr></table></body></html>`
	text := email("News <n@news.example>", "Confirm", "<t@x>", "")
	text["plain"] = "Confirm here: https://news.example/confirm?t=1"
	for name, body := range map[string]map[string]any{"html": email("News <n@news.example>", "Confirm", "<h@x>", button), "text": text} {
		res := do(t, server, http.MethodPost, inboundPath, "", body)
		var reply inboundReply
		decode(t, res, &reply)
		if !strings.Contains(reply.Item.ContentMarkdown, "https://news.example/confirm?t=1") {
			t.Errorf("%s lost the link: %q", name, reply.Item.ContentMarkdown)
		}
	}
}

func TestInboundBasicAuth(t *testing.T) {
	store, err := db.Open(filepath.Join(t.TempDir(), "t.db"), time.UTC)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	handler := NewOptions(store, Options{Token: "api", InboundToken: "mail"})
	call := func(method, path, password string) int {
		req := httptest.NewRequest(method, path, strings.NewReader(`{"headers":{"from":"a@b.example"},"plain":"hi"}`))
		if password != "" {
			req.SetBasicAuth("cloudmailin", password)
		}
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		return rec.Code
	}
	for _, c := range []struct {
		method, path, password string
		want                   int
	}{
		{http.MethodPost, inboundPath, "mail", http.StatusOK},
		{http.MethodPost, inboundPath, "wrong", http.StatusUnauthorized},
		{http.MethodPost, inboundPath, "", http.StatusUnauthorized},
		{http.MethodGet, "/v1/sources", "mail", http.StatusUnauthorized},
	} {
		if got := call(c.method, c.path, c.password); got != c.want {
			t.Errorf("%s %s %q: %d, want %d", c.method, c.path, c.password, got, c.want)
		}
	}
}
