package db

import (
	"database/sql"
	"errors"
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

// FillArticle stores the article fetched for a link item and opens it in the
// reader. An item that already has text keeps it.
func (s *Store) FillArticle(id, markdown, plain, excerpt string) error {
	return s.withTx(func(tx *sql.Tx) error {
		return fillFromTx(tx, id, "", markdown, plain, excerpt, "reader", Now())
	})
}

// SetOpenMode changes where an item opens.
func (s *Store) SetOpenMode(id, mode string) error {
	_, err := s.SQL.Exec(`UPDATE items SET open_mode = ?, updated_at = ? WHERE id = ?`, mode, Now(), id)
	return err
}
