package db

import (
	"database/sql"
	"errors"
	"fmt"
	"strings"
)

// One link is one item. When an item arrives whose URLKey matches an item
// that already exists in another enabled source, it merges into that item
// rather than becoming a second row. The first item keeps its source, title
// and day; the newcomer contributes what the first lacks (a discussion link,
// article text) and its initial state (saved to Later, read).
//
// Digest entries and podcast episodes never merge: the digest replaces its
// own entries each run, and episodes often share their show's URL.

// mergeKeyTx returns the URLKey that write merges on, or "" if it never merges.
func mergeKeyTx(tx *sql.Tx, write ItemWrite) (string, error) {
	if strings.HasPrefix(write.ExternalID, "mldigest:") {
		return "", nil
	}
	var sourceType string
	err := tx.QueryRow(`SELECT source_type FROM sources WHERE id = ?`, write.SourceID).Scan(&sourceType)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	return mergeKey(sourceType, write.ExternalID, write.CanonicalURL), nil
}

func mergeKey(sourceType, externalID, canonical string) string {
	if sourceType == "podcast" || strings.HasPrefix(externalID, "mldigest:") {
		return ""
	}
	return URLKey(canonical)
}

// findByURLKeyTx returns the oldest item with key in another enabled
// source. Within one source, distinct GUIDs stay distinct items even when
// they share a link.
func findByURLKeyTx(tx *sql.Tx, key, sourceID string) (string, error) {
	var id string
	err := tx.QueryRow(`
SELECT i.id FROM items i JOIN sources src ON src.id = i.source_id
WHERE i.url_key = ? AND i.source_id != ? AND src.enabled = 1
ORDER BY i.created_at, i.id
LIMIT 1
`, key, sourceID).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return id, err
}

// fillFromTx gives item id what write has and it lacks: a discussion link,
// and article text with the reader open mode that goes with it.
func fillFromTx(tx *sql.Tx, id, discussion, markdown, plain, excerpt, openMode, now string) error {
	var hasContent bool
	if err := tx.QueryRow(`SELECT IFNULL(content_markdown, '') != '' FROM items WHERE id = ?`, id).Scan(&hasContent); err != nil {
		return err
	}
	if _, err := tx.Exec(`
UPDATE items SET discussion_url = ?, updated_at = ?
WHERE id = ? AND IFNULL(discussion_url, '') = '' AND ? != ''
`, discussion, now, id, discussion); err != nil {
		return err
	}
	if hasContent || strings.TrimSpace(markdown) == "" {
		return nil
	}
	mode := "open_mode"
	if openMode == "reader" {
		mode = "'reader'"
	}
	if _, err := tx.Exec(`
UPDATE items SET content_markdown = ?, plain_text = ?, excerpt = COALESCE(NULLIF(excerpt, ''), ?), open_mode = `+mode+`, updated_at = ?
WHERE id = ?
`, markdown, plain, NullString(excerpt), now, id); err != nil {
		return err
	}
	return reindexTx(tx, id)
}

// mergeDuplicatesOnce fills items.url_key and folds together items that
// already share one, from before ingest merged them.
func (s *Store) mergeDuplicatesOnce() error {
	const migration = "url_key_v1"
	var n int
	if err := s.SQL.QueryRow(`SELECT COUNT(*) FROM schema_migrations WHERE id = ?`, migration).Scan(&n); err != nil {
		return err
	}
	if n > 0 {
		return nil
	}
	err := s.withTx(func(tx *sql.Tx) error {
		type entry struct {
			id         string
			sourceID   string
			enabled    bool
			hasContent bool
		}
		rows, err := tx.Query(`
SELECT i.id, i.source_id, i.canonical_url, i.external_id, src.source_type, src.enabled, IFNULL(i.content_markdown, '') != ''
FROM items i JOIN sources src ON src.id = i.source_id
ORDER BY i.created_at, i.id
`)
		if err != nil {
			return err
		}
		groups := map[string][]entry{}
		var order []string
		keys := map[string]string{}
		for rows.Next() {
			var e entry
			var canonical, external, sourceType string
			var enabled int
			if err := rows.Scan(&e.id, &e.sourceID, &canonical, &external, &sourceType, &enabled, &e.hasContent); err != nil {
				rows.Close()
				return err
			}
			e.enabled = enabled == 1
			key := mergeKey(sourceType, external, canonical)
			if key == "" {
				continue
			}
			keys[e.id] = key
			if _, ok := groups[key]; !ok {
				order = append(order, key)
			}
			groups[key] = append(groups[key], e)
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return err
		}
		for id, key := range keys {
			if _, err := tx.Exec(`UPDATE items SET url_key = ? WHERE id = ?`, key, id); err != nil {
				return err
			}
		}
		for _, key := range order {
			group := groups[key]
			if len(group) < 2 {
				continue
			}
			// Keep an item from an enabled source, preferring one with text;
			// rows are already oldest first.
			keep := 0
			score := func(e entry) int {
				n := 0
				if e.enabled {
					n += 2
				}
				if e.hasContent {
					n++
				}
				return n
			}
			for i, e := range group {
				if score(e) > score(group[keep]) {
					keep = i
				}
			}
			// Items from the keeper's own source stay, as at ingest.
			var others []string
			for i, e := range group {
				if i != keep && e.sourceID != group[keep].sourceID {
					others = append(others, e.id)
				}
			}
			if len(others) == 0 {
				continue
			}
			if err := mergeItemsTx(tx, group[keep].id, others); err != nil {
				return fmt.Errorf("merge %s: %w", key, err)
			}
		}
		_, err = tx.Exec(`INSERT INTO schema_migrations (id, applied_at) VALUES (?, ?)`, migration, Now())
		return err
	})
	if err != nil {
		return fmt.Errorf("merge duplicates: %w", err)
	}
	return nil
}

// mergeItemsTx folds others into keep and deletes them. keep gains what they
// had and it lacked, their highlights, and their state: read if any was
// read, in Later if any was saved, a favorite if any was.
func mergeItemsTx(tx *sql.Tx, keep string, others []string) error {
	now := Now()
	if err := ensureStateTx(tx, keep, now); err != nil {
		return err
	}
	var inLater int
	var saved, read, favorited sql.NullString
	var progress float64
	if err := tx.QueryRow(`SELECT in_later, saved_at, read_at, read_progress, favorited_at FROM user_item_state WHERE item_id = ?`, keep).
		Scan(&inLater, &saved, &read, &progress, &favorited); err != nil {
		return err
	}
	earliest := func(a, b sql.NullString) sql.NullString {
		if !a.Valid || (b.Valid && b.String < a.String) {
			return b
		}
		return a
	}
	for _, id := range others {
		var discussion, markdown, excerpt sql.NullString
		var plain, mode string
		if err := tx.QueryRow(`SELECT discussion_url, content_markdown, plain_text, excerpt, open_mode FROM items WHERE id = ?`, id).
			Scan(&discussion, &markdown, &plain, &excerpt, &mode); err != nil {
			return err
		}
		if err := fillFromTx(tx, keep, discussion.String, markdown.String, plain, excerpt.String, mode, now); err != nil {
			return err
		}
		var otherLater int
		var otherSaved, otherRead, otherFavorited sql.NullString
		var otherProgress float64
		err := tx.QueryRow(`SELECT in_later, saved_at, read_at, read_progress, favorited_at FROM user_item_state WHERE item_id = ?`, id).
			Scan(&otherLater, &otherSaved, &otherRead, &otherProgress, &otherFavorited)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		if err == nil {
			if otherLater == 1 {
				inLater = 1
				saved = earliest(saved, otherSaved)
			}
			read = earliest(read, otherRead)
			favorited = earliest(favorited, otherFavorited)
			progress = max(progress, otherProgress)
		}
		if _, err := tx.Exec(`UPDATE highlights SET item_id = ? WHERE item_id = ?`, keep, id); err != nil {
			return err
		}
		if _, err := tx.Exec(`DELETE FROM items_fts WHERE rowid = (SELECT rowid FROM items WHERE id = ?)`, id); err != nil {
			return err
		}
		if _, err := tx.Exec(`DELETE FROM items WHERE id = ?`, id); err != nil {
			return err
		}
	}
	if inLater == 1 && !saved.Valid {
		saved = sql.NullString{String: now, Valid: true}
	}
	settleShelf(&inLater, &saved, &read, false)
	if _, err := tx.Exec(`
UPDATE user_item_state SET in_later = ?, saved_at = ?, read_at = ?, read_progress = ?, favorited_at = ?, updated_at = ?
WHERE item_id = ?
`, inLater, saved, read, progress, favorited, now, keep); err != nil {
		return err
	}
	return reindexTx(tx, keep)
}
