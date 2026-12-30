package db

import (
	"database/sql"
	"math"
	"time"
)

// Engagement weights: how strongly each action says "more like this".
const (
	weightFavorite = 3.0
	weightLater    = 2.0
	weightDeepRead = 1.5 // read past 30%
	weightRead     = 0.5 // marked read without reading far
)

// SourceEngagement is how much of a source you saw and how much you acted
// on, each item weighted by how recent it is.
type SourceEngagement struct {
	Shown   float64
	Engaged float64
}

// tasteHalfLife is how fast old activity fades.
const tasteHalfLife = 30 * 24 * time.Hour

// Engagement totals, per source, the items of the last 60 days and what
// you did with them. Trashed items count as shown and not engaged.
func (s *Store) Engagement(now time.Time) (map[string]SourceEngagement, error) {
	since := now.Add(-60 * 24 * time.Hour).UTC().Format(time.RFC3339)
	rows, err := s.SQL.Query(`
SELECT i.source_id, i.published_at, IFNULL(st.in_later, 0), st.read_at, IFNULL(st.read_progress, 0), st.favorited_at, st.trashed_at
FROM items i LEFT JOIN user_item_state st ON st.item_id = i.id
WHERE i.published_at >= ?`, since)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]SourceEngagement{}
	for rows.Next() {
		var src, published string
		var inLater int
		var progress float64
		var readAt, favorited, trashed sql.NullString
		if err := rows.Scan(&src, &published, &inLater, &readAt, &progress, &favorited, &trashed); err != nil {
			return nil, err
		}
		decay := 1.0
		if t, err := time.Parse(time.RFC3339, published); err == nil {
			decay = halfLife(now.Sub(t))
		}
		e := out[src]
		e.Shown += decay
		if !trashed.Valid {
			e.Engaged += decay * engagementWeight(inLater == 1, readAt.Valid, progress, favorited.Valid)
		}
		out[src] = e
	}
	return out, rows.Err()
}

// TasteItem is an item you engaged with, for topic affinity.
type TasteItem struct {
	ID   string
	Text string
}

// TasteItems returns up to limit items you favourited, saved to Later,
// read past 30%, or picked on /tune, most recently engaged first.
func (s *Store) TasteItems(limit int) ([]TasteItem, error) {
	rows, err := s.SQL.Query(`
SELECT i.id, i.title, IFNULL(i.excerpt, ''), i.plain_text FROM items i
JOIN (
  SELECT st.item_id AS id, MAX(IFNULL(st.favorited_at, ''), IFNULL(st.saved_at, ''), IFNULL(st.read_at, '')) AS at
  FROM user_item_state st
  WHERE st.trashed_at IS NULL
    AND (st.favorited_at IS NOT NULL OR st.in_later = 1 OR (st.read_at IS NOT NULL AND st.read_progress >= 0.3))
  UNION ALL
  SELECT winner_id, created_at FROM item_picks
) e ON e.id = i.id
GROUP BY i.id
ORDER BY MAX(e.at) DESC, i.id
LIMIT ?`, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []TasteItem
	for rows.Next() {
		var id, title, excerpt, plain string
		if err := rows.Scan(&id, &title, &excerpt, &plain); err != nil {
			return nil, err
		}
		out = append(out, TasteItem{ID: id, Text: EmbedText(title, excerpt, plain)})
	}
	return out, rows.Err()
}

func engagementWeight(inLater, read bool, progress float64, favorite bool) float64 {
	w := 0.0
	if favorite {
		w = max(w, weightFavorite)
	}
	if inLater {
		w = max(w, weightLater)
	}
	if read && progress >= 0.3 {
		w = max(w, weightDeepRead)
	} else if read {
		w = max(w, weightRead)
	}
	return w
}

func halfLife(age time.Duration) float64 {
	if age < 0 {
		return 1
	}
	return math.Exp2(-float64(age) / float64(tasteHalfLife))
}
