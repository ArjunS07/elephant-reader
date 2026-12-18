package db

import (
	"database/sql"
	"fmt"

	"elephant/internal/model"
)

// InboxID is the id of the folder that replaces the old "All" feed.
const InboxID = "fld_inbox"

// matchingRules is the folder_rules rows that apply to each item: a source
// rule, or a type rule when the same folder has no rule for that source.
// It expects items i and sources src in scope.
const matchingRules = `
JOIN folder_rules r ON (
  (r.match = 'source' AND r.match_value = src.id)
  OR (r.match = 'type' AND r.match_value = src.source_type AND NOT EXISTS (
    SELECT 1 FROM folder_rules o
    WHERE o.folder_id = r.folder_id AND o.match = 'source' AND o.match_value = src.id
  ))
)`

// seedFoldersOnce creates Inbox with an uncapped rule for every source type,
// so Inbox holds exactly what the old "All" feed showed, then backfills
// membership. Every backfilled item is pinned: history is never re-capped.
func (s *Store) seedFoldersOnce() error {
	const id = "folders_v1"
	var n int
	if err := s.SQL.QueryRow(`SELECT COUNT(*) FROM schema_migrations WHERE id = ?`, id).Scan(&n); err != nil {
		return err
	}
	if n > 0 {
		return nil
	}
	if err := s.withTx(func(tx *sql.Tx) error {
		now := Now()
		if _, err := tx.Exec(`
INSERT OR IGNORE INTO folders (id, name, position, is_inbox, created_at, updated_at)
VALUES (?, 'Inbox', 0, 1, ?, ?)`, InboxID, now, now); err != nil {
			return err
		}
		for _, sourceType := range model.SourceTypes {
			if _, err := tx.Exec(`
INSERT OR IGNORE INTO folder_rules (id, folder_id, match, match_value, cap_count, cap_period, created_at, updated_at)
VALUES (?, ?, 'type', ?, NULL, 'day', ?, ?)`, "rule_inbox_"+sourceType, InboxID, sourceType, now, now); err != nil {
				return err
			}
		}
		if _, err := tx.Exec(`
INSERT OR IGNORE INTO item_folders (folder_id, item_id, published_day, period, score, admitted_at, pinned_at)
SELECT r.folder_id, i.id, i.published_day, i.published_day, 0, ?, ?
FROM items i
JOIN sources src ON src.id = i.source_id
`+matchingRules+`
WHERE r.cap_count IS NULL`, now, now); err != nil {
			return err
		}
		_, err := tx.Exec(`INSERT INTO schema_migrations (id, applied_at) VALUES (?, ?)`, id, now)
		return err
	}); err != nil {
		return fmt.Errorf("seed folders: %w", err)
	}
	return nil
}

// placeItemTx admits an item to every folder whose matching rule has no cap,
// and keeps the copied published_day in step when an update moves the item
// to another day. Capped rules are applied after the sync, not per item.
func placeItemTx(tx *sql.Tx, itemID, now string) error {
	if _, err := tx.Exec(`
INSERT OR IGNORE INTO item_folders (folder_id, item_id, published_day, period, score, admitted_at)
SELECT r.folder_id, i.id, i.published_day, i.published_day, 0, ?
FROM items i
JOIN sources src ON src.id = i.source_id
`+matchingRules+`
WHERE i.id = ? AND r.cap_count IS NULL`, now, itemID); err != nil {
		return err
	}
	_, err := tx.Exec(`
UPDATE item_folders
SET published_day = (SELECT published_day FROM items WHERE id = ?)
WHERE item_id = ? AND published_day != (SELECT published_day FROM items WHERE id = ?)`, itemID, itemID, itemID)
	return err
}

// ListFolders returns every folder in chip order, Inbox first.
func (s *Store) ListFolders() ([]model.Folder, error) {
	rows, err := s.SQL.Query(`
SELECT id, name, position, is_inbox, created_at, updated_at
FROM folders
ORDER BY is_inbox DESC, position, name`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []model.Folder{}
	for rows.Next() {
		var f model.Folder
		var inbox int
		if err := rows.Scan(&f.ID, &f.Name, &f.Position, &inbox, &f.CreatedAt, &f.UpdatedAt); err != nil {
			return nil, err
		}
		f.IsInbox = inbox == 1
		out = append(out, f)
	}
	return out, rows.Err()
}

// FolderExists reports whether id names a folder.
func (s *Store) FolderExists(id string) (bool, error) {
	var n int
	err := s.SQL.QueryRow(`SELECT COUNT(*) FROM folders WHERE id = ?`, id).Scan(&n)
	return n > 0, err
}
