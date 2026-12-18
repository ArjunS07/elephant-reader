// Package embed fills item_embeddings from the Voyage AI embeddings API.
// It is optional: with no API key nothing runs, and the feed ranker falls
// back to TF-IDF vectors computed on the fly.
package embed

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"math"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"

	"elephant/internal/db"
)

const (
	defaultModel = "voyage-4-lite"
	// 512 dimensions is 2 KB an item and plenty for telling topics apart.
	dimensions    = 512
	batchSize     = 128
	defaultBudget = 20_000_000 // tokens a month; about $0.40 at $0.02 per 1M
	// perRunLimit bounds one run, so a first backfill spreads over a few
	// syncs instead of holding the machine awake.
	perRunLimit = 2000
)

// Client calls the embeddings API.
type Client struct {
	Key      string
	Model    string
	Endpoint string
	HTTP     *http.Client
	// MonthlyTokens caps tokens sent per calendar month (UTC).
	MonthlyTokens int
}

// FromEnv returns a client when VOYAGE_API_KEY is set, else nil.
func FromEnv() *Client {
	key := strings.TrimSpace(os.Getenv("VOYAGE_API_KEY"))
	if key == "" {
		return nil
	}
	budget := defaultBudget
	if raw := strings.TrimSpace(os.Getenv("ELEPHANT_EMBED_MONTHLY_TOKENS")); raw != "" {
		if n, err := strconv.Atoi(raw); err == nil && n >= 0 {
			budget = n
		} else {
			log.Printf("embed: ignoring ELEPHANT_EMBED_MONTHLY_TOKENS=%q", raw)
		}
	}
	return &Client{
		Key:           key,
		Model:         defaultModel,
		Endpoint:      "https://api.voyageai.com/v1/embeddings",
		HTTP:          &http.Client{Timeout: 60 * time.Second},
		MonthlyTokens: budget,
	}
}

// ModelName is the name vectors are stored under, or "" for a nil client.
func (c *Client) ModelName() string {
	if c == nil {
		return ""
	}
	return c.Model
}

// Embed returns one unit vector per text and the tokens billed.
func (c *Client) Embed(ctx context.Context, texts []string) ([][]float32, int, error) {
	body, err := json.Marshal(map[string]any{
		"input":            texts,
		"model":            c.Model,
		"input_type":       "document",
		"output_dimension": dimensions,
		"truncation":       true,
	})
	if err != nil {
		return nil, 0, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.Endpoint, bytes.NewReader(body))
	if err != nil {
		return nil, 0, err
	}
	req.Header.Set("Authorization", "Bearer "+c.Key)
	req.Header.Set("Content-Type", "application/json")
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return nil, 0, err
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 64<<20))
	if err != nil {
		return nil, 0, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, 0, fmt.Errorf("embeddings API: %s: %s", resp.Status, strings.TrimSpace(string(raw[:min(len(raw), 300)])))
	}
	var out struct {
		Data []struct {
			Embedding []float32 `json:"embedding"`
			Index     int       `json:"index"`
		} `json:"data"`
		Usage struct {
			TotalTokens int `json:"total_tokens"`
		} `json:"usage"`
	}
	if err := json.Unmarshal(raw, &out); err != nil {
		return nil, 0, err
	}
	vecs := make([][]float32, len(texts))
	for _, d := range out.Data {
		if d.Index < 0 || d.Index >= len(texts) {
			return nil, 0, errors.New("embeddings API: index out of range")
		}
		vecs[d.Index] = normalize(d.Embedding)
	}
	for i, v := range vecs {
		if v == nil {
			return nil, 0, fmt.Errorf("embeddings API: no vector for input %d", i)
		}
	}
	return vecs, out.Usage.TotalTokens, nil
}

// Fill embeds items that have no vector yet, newest first, until none are
// left, the run limit is reached, or the month's token budget is spent.
// It returns how many items it embedded.
func (c *Client) Fill(ctx context.Context, store *db.Store) (int, error) {
	if c == nil {
		return 0, nil
	}
	month := time.Now().UTC().Format("2006-01")
	done := 0
	for done < perRunLimit {
		spent, err := store.EmbeddingTokens(month)
		if err != nil {
			return done, err
		}
		if spent >= c.MonthlyTokens {
			log.Printf("embed: monthly budget of %d tokens reached; ranking falls back to TF-IDF for new items", c.MonthlyTokens)
			return done, nil
		}
		batch, err := store.ItemsMissingEmbedding(c.Model, min(batchSize, perRunLimit-done))
		if err != nil || len(batch) == 0 {
			return done, err
		}
		texts := make([]string, len(batch))
		for i, in := range batch {
			texts[i] = in.Text
		}
		vecs, tokens, err := c.Embed(ctx, texts)
		if err != nil {
			return done, err
		}
		if err := store.AddEmbeddingTokens(month, tokens); err != nil {
			return done, err
		}
		saved := make(map[string][]float32, len(batch))
		for i, in := range batch {
			saved[in.ID] = vecs[i]
		}
		if err := store.SaveEmbeddings(c.Model, saved); err != nil {
			return done, err
		}
		done += len(batch)
	}
	return done, nil
}

func normalize(v []float32) []float32 {
	var sum float64
	for _, x := range v {
		sum += float64(x) * float64(x)
	}
	if sum == 0 {
		return v
	}
	scale := float32(1 / math.Sqrt(sum))
	out := make([]float32, len(v))
	for i, x := range v {
		out[i] = x * scale
	}
	return out
}
