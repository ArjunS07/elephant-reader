package db

import (
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"unicode/utf8"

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

// ErrInboxFixed is returned when asked to delete Inbox.
var ErrInboxFixed = errors.New("inbox can't be deleted")

// ErrFolderName is returned for an empty, overlong or duplicate folder name.
var ErrFolderName = errors.New("folder name must be 1 to 48 characters and unique")

func cleanFolderName(name string) (string, error) {
	name = strings.TrimSpace(name)
	if name == "" || utf8.RuneCountInString(name) > 48 {
		return "", ErrFolderName
	}
	return name, nil
}

func (s *Store) GetFolder(id string) (model.Folder, error) {
	var f model.Folder
	var inbox int
	err := s.SQL.QueryRow(`SELECT id, name, position, is_inbox, created_at, updated_at FROM folders WHERE id = ?`, id).
		Scan(&f.ID, &f.Name, &f.Position, &inbox, &f.CreatedAt, &f.UpdatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return f, ErrNotFound
	}
	f.IsInbox = inbox == 1
	return f, err
}

// CreateFolder adds an empty folder after the others. Its rules decide what it holds.
func (s *Store) CreateFolder(name string) (model.Folder, error) {
	name, err := cleanFolderName(name)
	if err != nil {
		return model.Folder{}, err
	}
	id := model.NewID("fld_")
	now := Now()
	if _, err := s.SQL.Exec(`
INSERT INTO folders (id, name, position, is_inbox, created_at, updated_at)
VALUES (?, ?, (SELECT IFNULL(MAX(position), 0) + 1 FROM folders), 0, ?, ?)`, id, name, now, now); err != nil {
		if strings.Contains(err.Error(), "UNIQUE") {
			return model.Folder{}, ErrFolderName
		}
		return model.Folder{}, err
	}
	return s.GetFolder(id)
}

// PatchFolder renames a folder or moves it to position, shifting the rest.
func (s *Store) PatchFolder(id string, name *string, position *int) (model.Folder, error) {
	if _, err := s.GetFolder(id); err != nil {
		return model.Folder{}, err
	}
	err := s.withTx(func(tx *sql.Tx) error {
		now := Now()
		if name != nil {
			clean, err := cleanFolderName(*name)
			if err != nil {
				return err
			}
			if _, err := tx.Exec(`UPDATE folders SET name = ?, updated_at = ? WHERE id = ?`, clean, now, id); err != nil {
				if strings.Contains(err.Error(), "UNIQUE") {
					return ErrFolderName
				}
				return err
			}
		}
		if position != nil {
			rows, err := tx.Query(`SELECT id FROM folders WHERE is_inbox = 0 AND id != ? ORDER BY position, name`, id)
			if err != nil {
				return err
			}
			var order []string
			for rows.Next() {
				var other string
				if err := rows.Scan(&other); err != nil {
					rows.Close()
					return err
				}
				order = append(order, other)
			}
			rows.Close()
			at := min(max(*position, 0), len(order))
			order = append(order[:at], append([]string{id}, order[at:]...)...)
			for i, fid := range order {
				if _, err := tx.Exec(`UPDATE folders SET position = ?, updated_at = ? WHERE id = ? AND is_inbox = 0`, i+1, now, fid); err != nil {
					return err
				}
			}
		}
		return nil
	})
	if err != nil {
		return model.Folder{}, err
	}
	return s.GetFolder(id)
}

// DeleteFolder removes a folder with its rules and membership. Items stay.
func (s *Store) DeleteFolder(id string) error {
	f, err := s.GetFolder(id)
	if err != nil {
		return err
	}
	if f.IsInbox {
		return ErrInboxFixed
	}
	_, err = s.SQL.Exec(`DELETE FROM folders WHERE id = ?`, id)
	return err
}

// folderByNameTx returns the id of the folder named name, creating it at the
// end of the list when there is none. Names match without regard to case.
func folderByNameTx(tx *sql.Tx, name, now string) (string, error) {
	name, err := cleanFolderName(name)
	if err != nil {
		return "", err
	}
	var id string
	err = tx.QueryRow(`SELECT id FROM folders WHERE is_inbox = 0 AND name = ? COLLATE NOCASE`, name).Scan(&id)
	if err == nil {
		return id, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return "", err
	}
	id = model.NewID("fld_")
	_, err = tx.Exec(`
INSERT INTO folders (id, name, position, is_inbox, created_at, updated_at)
VALUES (?, ?, (SELECT IFNULL(MAX(position), 0) + 1 FROM folders), 0, ?, ?)`, id, name, now, now)
	return id, err
}

// sourcesByFormatOnce makes a source's folder field name its format only,
// and moves ML Digest sources into Papers.
func (s *Store) sourcesByFormatOnce() error {
	const id = "sources_by_format_v1"
	var n int
	if err := s.SQL.QueryRow(`SELECT COUNT(*) FROM schema_migrations WHERE id = ?`, id).Scan(&n); err != nil {
		return err
	}
	if n > 0 {
		return nil
	}
	if err := s.withTx(func(tx *sql.Tx) error {
		now := Now()
		type row struct{ id, sourceType, folder string }
		rows, err := tx.Query(`SELECT id, source_type, folder FROM sources`)
		if err != nil {
			return err
		}
		var all []row
		for rows.Next() {
			var r row
			if err := rows.Scan(&r.id, &r.sourceType, &r.folder); err != nil {
				rows.Close()
				return err
			}
			all = append(all, r)
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return err
		}
		for _, r := range all {
			sourceType, label := model.ByFormat(r.sourceType, r.folder)
			if _, err := tx.Exec(`UPDATE sources SET source_type = ?, folder = ?, updated_at = ? WHERE id = ?`,
				sourceType, label, now, r.id); err != nil {
				return err
			}
		}
		_, err = tx.Exec(`INSERT INTO schema_migrations (id, applied_at) VALUES (?, ?)`, id, now)
		return err
	}); err != nil {
		return fmt.Errorf("sources by format: %w", err)
	}
	return nil
}

// foldersByFormatOnce makes the folders formats only: it deletes every folder
// that is not Inbox or a format (the topic folders AI, Econ, ...), and gives
// each format with sources a folder holding the whole type, uncapped. Items
// already there are pinned, as at seeding.
func (s *Store) foldersByFormatOnce() error {
	const id = "folders_by_format_v1"
	var n int
	if err := s.SQL.QueryRow(`SELECT COUNT(*) FROM schema_migrations WHERE id = ?`, id).Scan(&n); err != nil {
		return err
	}
	if n > 0 {
		return nil
	}
	if err := s.withTx(func(tx *sql.Tx) error {
		now := Now()
		rows, err := tx.Query(`SELECT id, name FROM folders WHERE is_inbox = 0`)
		if err != nil {
			return err
		}
		var drop []string
		for rows.Next() {
			var folderID, name string
			if err := rows.Scan(&folderID, &name); err != nil {
				rows.Close()
				return err
			}
			if !isFolderFormat(name) {
				drop = append(drop, folderID)
			}
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return err
		}
		for _, folderID := range drop {
			for _, stmt := range []string{
				`DELETE FROM item_folders WHERE folder_id = ?`,
				`DELETE FROM folder_rules WHERE folder_id = ?`,
				`DELETE FROM folders WHERE id = ?`,
			} {
				if _, err := tx.Exec(stmt, folderID); err != nil {
					return err
				}
			}
		}
		for _, sourceType := range model.FolderFormats {
			var count int
			if err := tx.QueryRow(`SELECT COUNT(*) FROM sources WHERE source_type = ?`, sourceType).Scan(&count); err != nil {
				return err
			}
			if count == 0 {
				continue
			}
			folderID, err := folderByNameTx(tx, model.FormatLabel(sourceType), now)
			if err != nil {
				return err
			}
			if _, err := tx.Exec(`
INSERT OR IGNORE INTO folder_rules (id, folder_id, match, match_value, cap_count, cap_period, created_at, updated_at)
VALUES (?, ?, 'type', ?, NULL, 'day', ?, ?)`, model.NewID("rule_"), folderID, sourceType, now, now); err != nil {
				return err
			}
		}
		if _, err := tx.Exec(`
INSERT OR IGNORE INTO item_folders (folder_id, item_id, published_day, period, score, admitted_at, pinned_at)
SELECT r.folder_id, i.id, i.published_day, i.published_day, 0, ?, ?
FROM items i
JOIN sources src ON src.id = i.source_id
`+matchingRules+`
JOIN folders f ON f.id = r.folder_id AND f.is_inbox = 0
WHERE r.cap_count IS NULL`, now, now); err != nil {
			return err
		}
		_, err = tx.Exec(`INSERT INTO schema_migrations (id, applied_at) VALUES (?, ?)`, id, now)
		return err
	}); err != nil {
		return fmt.Errorf("folders by format: %w", err)
	}
	return nil
}

// isFolderFormat reports whether a folder name is a format's label.
func isFolderFormat(name string) bool {
	for _, sourceType := range model.FolderFormats {
		if strings.EqualFold(strings.TrimSpace(name), model.FormatLabel(sourceType)) {
			return true
		}
	}
	return false
}
