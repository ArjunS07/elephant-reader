package db

import (
	"database/sql"
	"encoding/binary"
	"math"
	"strings"
)

// EmbedInput is the text to embed for one item.
type EmbedInput struct {
	ID   string
	Text string
}

// embedTextChars bounds how much body text goes to the embeddings API per
// item: enough to say what it's about, and cheap.
const embedTextChars = 1500

// ItemsMissingEmbedding returns up to limit items with no vector for model,
// newest first, so a backfill reaches the days you're reading first.
func (s *Store) ItemsMissingEmbedding(model string, limit int) ([]EmbedInput, error) {
	rows, err := s.SQL.Query(`
SELECT i.id, i.title, IFNULL(i.excerpt, ''), i.plain_text
FROM items i
WHERE NOT EXISTS (SELECT 1 FROM item_embeddings e WHERE e.item_id = i.id AND e.model = ?)
ORDER BY i.published_at DESC, i.id DESC
LIMIT ?`, model, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []EmbedInput
	for rows.Next() {
		var id, title, excerpt, plain string
		if err := rows.Scan(&id, &title, &excerpt, &plain); err != nil {
			return nil, err
		}
		out = append(out, EmbedInput{ID: id, Text: EmbedText(title, excerpt, plain)})
	}
	return out, rows.Err()
}

// EmbedText is what represents an item's topic: its title, then the
// excerpt or the start of the body.
func EmbedText(title, excerpt, plain string) string {
	body := strings.TrimSpace(plain)
	if body == "" {
		body = strings.TrimSpace(excerpt)
	}
	if r := []rune(body); len(r) > embedTextChars {
		body = string(r[:embedTextChars])
	}
	return strings.TrimSpace(strings.TrimSpace(title) + "\n\n" + body)
}

// SaveEmbeddings stores vectors for model, replacing any already there.
func (s *Store) SaveEmbeddings(model string, vectors map[string][]float32) error {
	now := Now()
	return s.withTx(func(tx *sql.Tx) error {
		// An item deleted since it was read for embedding is skipped, not an error.
		stmt, err := tx.Prepare(`INSERT INTO item_embeddings (item_id, model, vector, created_at)
SELECT ?, ?, ?, ? WHERE EXISTS (SELECT 1 FROM items WHERE id = ?)
ON CONFLICT (item_id, model) DO UPDATE SET vector = excluded.vector, created_at = excluded.created_at`)
		if err != nil {
			return err
		}
		defer stmt.Close()
		for id, vec := range vectors {
			if _, err := stmt.Exec(id, model, encodeVector(vec), now, id); err != nil {
				return err
			}
		}
		return nil
	})
}

// Embeddings returns the stored vectors for ids under model. Items without
// one are absent from the map.
func (s *Store) Embeddings(model string, ids []string) (map[string][]float32, error) {
	out := make(map[string][]float32, len(ids))
	for start := 0; start < len(ids); start += 500 {
		chunk := ids[start:min(start+500, len(ids))]
		args := make([]any, 0, len(chunk)+1)
		args = append(args, model)
		for _, id := range chunk {
			args = append(args, id)
		}
		rows, err := s.SQL.Query(`SELECT item_id, vector FROM item_embeddings WHERE model = ? AND item_id IN (?`+strings.Repeat(",?", len(chunk)-1)+`)`, args...)
		if err != nil {
			return nil, err
		}
		for rows.Next() {
			var id string
			var blob []byte
			if err := rows.Scan(&id, &blob); err != nil {
				rows.Close()
				return nil, err
			}
			out[id] = decodeVector(blob)
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return nil, err
		}
	}
	return out, nil
}

// EmbeddingTokens returns the tokens spent in month (YYYY-MM).
func (s *Store) EmbeddingTokens(month string) (int, error) {
	var n int
	err := s.SQL.QueryRow(`SELECT tokens FROM embedding_usage WHERE month = ?`, month).Scan(&n)
	if err == sql.ErrNoRows {
		return 0, nil
	}
	return n, err
}

// AddEmbeddingTokens records tokens spent in month.
func (s *Store) AddEmbeddingTokens(month string, tokens int) error {
	_, err := s.SQL.Exec(`INSERT INTO embedding_usage (month, tokens) VALUES (?, ?)
ON CONFLICT (month) DO UPDATE SET tokens = tokens + excluded.tokens`, month, tokens)
	return err
}

func encodeVector(vec []float32) []byte {
	out := make([]byte, 4*len(vec))
	for i, v := range vec {
		binary.LittleEndian.PutUint32(out[4*i:], math.Float32bits(v))
	}
	return out
}

func decodeVector(blob []byte) []float32 {
	out := make([]float32, len(blob)/4)
	for i := range out {
		out[i] = math.Float32frombits(binary.LittleEndian.Uint32(blob[4*i:]))
	}
	return out
}
