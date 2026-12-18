package embed

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
	"time"

	"elephant/internal/db"
	"elephant/internal/model"
)

func openStore(t *testing.T) *db.Store {
	t.Helper()
	store, err := db.Open(filepath.Join(t.TempDir(), "e.db"), time.UTC)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = store.Close() })
	return store
}

func addItems(t *testing.T, store *db.Store, n int) {
	t.Helper()
	src, err := store.InsertSource(model.Source{ID: "src", Name: "Blog", SourceType: "rss", Folder: "Blogs", DefaultOpenMode: "reader", DefaultQueue: "feed", Enabled: true})
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < n; i++ {
		_, err := store.InsertItem(db.ItemWrite{
			SourceID: src.ID, ID: fmt.Sprint("item", i), ExternalID: string(rune('a' + i)), CanonicalURL: "https://example.com/" + string(rune('a'+i)),
			Title: "Post " + string(rune('A'+i)), PublishedAt: "2026-12-17T10:00:00Z", PublishedDay: "2026-12-17", OpenMode: "reader", ActionURL: "https://example.com/", PlainText: "Body text.",
		}, nil)
		if err != nil {
			t.Fatal(err)
		}
	}
}

// fakeAPI answers like the embeddings API: a 3-dimensional vector per
// input and 10 tokens per input.
func fakeAPI(t *testing.T, calls *int) *httptest.Server {
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		*calls++
		if r.Header.Get("Authorization") != "Bearer key" {
			t.Errorf("auth header %q", r.Header.Get("Authorization"))
		}
		var req struct {
			Input []string `json:"input"`
			Model string   `json:"model"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			t.Error(err)
		}
		type datum struct {
			Embedding []float32 `json:"embedding"`
			Index     int       `json:"index"`
		}
		resp := struct {
			Data  []datum        `json:"data"`
			Usage map[string]int `json:"usage"`
		}{Usage: map[string]int{"total_tokens": 10 * len(req.Input)}}
		// Reverse order, to check vectors are matched by index.
		for i := len(req.Input) - 1; i >= 0; i-- {
			resp.Data = append(resp.Data, datum{Embedding: []float32{float32(i + 1), 0, 0}, Index: i})
		}
		_ = json.NewEncoder(w).Encode(resp)
	}))
}

func TestFillStoresVectorsAndUsage(t *testing.T) {
	store := openStore(t)
	addItems(t, store, 3)
	calls := 0
	api := fakeAPI(t, &calls)
	defer api.Close()
	client := &Client{Key: "key", Model: "test-model", Endpoint: api.URL, HTTP: api.Client(), MonthlyTokens: 1000}

	n, err := client.Fill(context.Background(), store)
	if err != nil || n != 3 {
		t.Fatalf("fill %d %v", n, err)
	}
	missing, err := store.ItemsMissingEmbedding("test-model", 10)
	if err != nil || len(missing) != 0 {
		t.Fatalf("missing after fill: %v %v", missing, err)
	}
	month := time.Now().UTC().Format("2006-01")
	if spent, _ := store.EmbeddingTokens(month); spent != 30 {
		t.Fatalf("tokens %d", spent)
	}
	// A second run has nothing to do and makes no call.
	before := calls
	if n, err := client.Fill(context.Background(), store); err != nil || n != 0 || calls != before {
		t.Fatalf("second fill %d %v calls %d", n, err, calls-before)
	}
	// Stored vectors are unit length.
	rows, err := store.ItemsMissingEmbedding("other-model", 10)
	if err != nil || len(rows) != 3 {
		t.Fatalf("other model %v %v", rows, err)
	}
	vecs, err := store.Embeddings("test-model", []string{rows[0].ID})
	if err != nil || len(vecs) != 1 {
		t.Fatalf("embeddings %v %v", vecs, err)
	}
	for _, v := range vecs {
		if v[0] != 1 {
			t.Fatalf("not normalized: %v", v)
		}
	}
}

func TestFillStopsAtBudget(t *testing.T) {
	store := openStore(t)
	addItems(t, store, 2)
	calls := 0
	api := fakeAPI(t, &calls)
	defer api.Close()
	month := time.Now().UTC().Format("2006-01")
	if err := store.AddEmbeddingTokens(month, 500); err != nil {
		t.Fatal(err)
	}
	client := &Client{Key: "key", Model: "m", Endpoint: api.URL, HTTP: api.Client(), MonthlyTokens: 500}
	n, err := client.Fill(context.Background(), store)
	if err != nil || n != 0 || calls != 0 {
		t.Fatalf("over budget: n %d err %v calls %d", n, err, calls)
	}
}

func TestNilClient(t *testing.T) {
	var c *Client
	if c.ModelName() != "" {
		t.Fatal("nil client has a model")
	}
	if n, err := c.Fill(context.Background(), nil); n != 0 || err != nil {
		t.Fatal("nil client should do nothing")
	}
}
