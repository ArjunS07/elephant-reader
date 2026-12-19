package api

import (
	"bytes"
	"io"
	"mime/multipart"
	"net/http"
	"strings"
	"testing"

	"elephant/internal/model"
)

func TestExportSourcesRoundTrip(t *testing.T) {
	server, store := newServer(t, "")
	defer server.Close()
	for _, src := range []model.Source{
		{ID: "src_a", Name: "Asterisk & Co", SourceType: "rss", Folder: "RSS", DefaultOpenMode: "reader", DefaultQueue: "feed", FeedURL: "https://a.example/feed.xml", Enabled: true},
		{ID: "src_b", Name: "Morning Note", SourceType: "newsletter", Folder: "Newsletters", DefaultOpenMode: "reader", DefaultQueue: "feed", EmailAlias: "morning", Enabled: false},
		{ID: "src_c", Name: "Papers", SourceType: "papers", Folder: "Papers", DefaultOpenMode: "reader", DefaultQueue: "feed", FeedURL: "https://c.example/rss", Enabled: true},
	} {
		if _, err := store.InsertSource(src); err != nil {
			t.Fatal(err)
		}
	}

	if err := store.FileSource("src_a", "AI"); err != nil {
		t.Fatal(err)
	}

	res := do(t, server, http.MethodGet, "/v1/sources/export", "", nil)
	opml, _ := io.ReadAll(res.Body)
	res.Body.Close()
	if res.StatusCode != http.StatusOK || !strings.Contains(res.Header.Get("Content-Disposition"), ".opml") {
		t.Fatalf("opml status %d headers %v", res.StatusCode, res.Header)
	}
	for _, want := range []string{`<outline text="AI"`, `xmlUrl="https://a.example/feed.xml"`, `Asterisk &amp; Co`, `elephantEmail="morning"`, `elephantPaused="true"`} {
		if !strings.Contains(string(opml), want) {
			t.Fatalf("opml missing %q:\n%s", want, opml)
		}
	}

	res = do(t, server, http.MethodGet, "/v1/sources/export?format=json", "", nil)
	var body struct {
		Sources []map[string]any `json:"sources"`
	}
	decode(t, res, &body)
	if len(body.Sources) != 3 || body.Sources[1]["emailAlias"] != "morning" || body.Sources[0]["etag"] != nil {
		t.Fatalf("json %+v", body)
	}

	res = do(t, server, http.MethodGet, "/v1/sources/export?format=csv", "", nil)
	res.Body.Close()
	if res.StatusCode != http.StatusBadRequest {
		t.Fatalf("bad format status %d", res.StatusCode)
	}

	// Importing the OPML into an empty library restores the feeds and folders.
	fresh, freshStore := newServer(t, "")
	defer fresh.Close()
	var buf bytes.Buffer
	form := multipart.NewWriter(&buf)
	part, _ := form.CreateFormFile("file", "sources.opml")
	_, _ = part.Write(opml)
	_ = form.Close()
	req, _ := http.NewRequest(http.MethodPost, fresh.URL+"/v1/sources/import", &buf)
	req.Header.Set("Content-Type", form.FormDataContentType())
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
	imported, err := freshStore.ListSources()
	if err != nil {
		t.Fatal(err)
	}
	folders := map[string]string{}
	for _, src := range imported {
		folders[src.FeedURL] = src.Folder
		if src.FeedURL == "https://c.example/rss" && src.SourceType != "papers" {
			t.Fatalf("papers source imported as %q", src.SourceType)
		}
	}
	if folders["https://a.example/feed.xml"] != "RSS" || folders["https://c.example/rss"] != "Papers" || len(imported) != 2 {
		t.Fatalf("imported %+v", imported)
	}
	topics, err := freshStore.SourceTopics()
	if err != nil {
		t.Fatal(err)
	}
	if len(topics) != 1 {
		t.Fatalf("topics %+v", topics)
	}
	for _, name := range topics {
		if name != "AI" {
			t.Fatalf("topics %+v", topics)
		}
	}
}
