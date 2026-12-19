package db

import (
	"database/sql"
	"embed"
	"fmt"
	"strings"
	"time"

	_ "modernc.org/sqlite"
)

//go:embed schema.sql
var schemaFS embed.FS

type Store struct {
	SQL *sql.DB
	Loc *time.Location
}

func Open(path string, loc *time.Location) (*Store, error) {
	if loc == nil {
		loc = time.UTC
	}
	dsn := "file:" + path + "?_pragma=busy_timeout(5000)&_pragma=foreign_keys(ON)&_pragma=journal_mode(WAL)&_pragma=synchronous(NORMAL)"
	sqlDB, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, err
	}
	sqlDB.SetMaxOpenConns(1)
	store := &Store{SQL: sqlDB, Loc: loc}
	if err := store.Migrate(); err != nil {
		_ = sqlDB.Close()
		return nil, err
	}
	return store, nil
}

func (s *Store) Close() error {
	return s.SQL.Close()
}

func (s *Store) Migrate() error {
	body, err := schemaFS.ReadFile("schema.sql")
	if err != nil {
		return err
	}
	if _, err := s.SQL.Exec(string(body)); err != nil {
		return fmt.Errorf("migrate: %w", err)
	}
	for _, col := range []struct {
		table, column, decl string
	}{
		{"sources", "etag", "TEXT"},
		{"sources", "last_modified", "TEXT"},
		{"sources", "last_error", "TEXT"},
		{"sources", "last_status", "TEXT"},
		{"items", "content_hash", "TEXT"},
		{"highlights", "color", "TEXT NOT NULL DEFAULT 'amber'"},
		{"user_item_state", "favorited_at", "TEXT"},
		{"user_item_state", "trashed_at", "TEXT"},
		{"user_preferences", "letter_spacing", "REAL NOT NULL DEFAULT 0"},
		{"items", "url_key", "TEXT"},
	} {
		if err := s.addColumn(col.table, col.column, col.decl); err != nil {
			return err
		}
	}
	if _, err := s.SQL.Exec(`CREATE INDEX IF NOT EXISTS items_url_key ON items(url_key) WHERE url_key IS NOT NULL`); err != nil {
		return err
	}
	// Partial, so it holds only favorites. Created after the column exists.
	if _, err := s.SQL.Exec(`CREATE INDEX IF NOT EXISTS state_favorited ON user_item_state(favorited_at) WHERE favorited_at IS NOT NULL`); err != nil {
		return err
	}
	if _, err := s.SQL.Exec(`CREATE INDEX IF NOT EXISTS state_trashed ON user_item_state(trashed_at) WHERE trashed_at IS NOT NULL`); err != nil {
		return err
	}
	// Existing databases created a global UNIQUE index on items.canonical_url.
	// Drop it on every startup; the statement is a no-op once the index is gone.
	if _, err := s.SQL.Exec(`DROP INDEX IF EXISTS items_canonical_url`); err != nil {
		return err
	}
	// items_source_id duplicated the leading column of UNIQUE(source_id,
	// external_id) and items_source_canonical, which serve the same lookups.
	if _, err := s.SQL.Exec(`DROP INDEX IF EXISTS items_source_id`); err != nil {
		return err
	}
	if err := s.relaxFontCheck(); err != nil {
		return err
	}
	// Read items leave Later (see settleShelf). Rows saved before that rule
	// can be both; read wins. Matches nothing once settled.
	if _, err := s.SQL.Exec(`UPDATE user_item_state SET in_later = 0, saved_at = NULL WHERE in_later = 1 AND read_at IS NOT NULL`); err != nil {
		return err
	}
	if err := s.rebuildFTSOnce(); err != nil {
		return err
	}
	if err := s.mergeDuplicatesOnce(); err != nil {
		return err
	}
	if err := s.purgeYouTubeShorts(); err != nil {
		return err
	}
	if err := s.dropOvercastLinks(); err != nil {
		return err
	}
	if err := s.seedFoldersOnce(); err != nil {
		return err
	}
	return s.sourcesByFormatOnce()
}

// relaxFontCheck drops the CHECKs on user_preferences.font_family and theme
// from databases created before fonts and themes were validated only by
// model.ValidFont and model.ValidTheme (the "auto" theme needs it).
// SQLite cannot drop a CHECK in place, so the one-row table is rebuilt. The
// test is the table's own DDL, so this is a no-op once it has run.
func (s *Store) relaxFontCheck() error {
	var ddl string
	if err := s.SQL.QueryRow(`SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'user_preferences'`).Scan(&ddl); err != nil {
		return err
	}
	if !strings.Contains(ddl, "font_family IN") && !strings.Contains(ddl, "theme IN") {
		return nil
	}
	return s.withTx(func(tx *sql.Tx) error {
		for _, stmt := range []string{
			`CREATE TABLE user_preferences_next (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  theme TEXT NOT NULL DEFAULT 'warm',
  font_family TEXT NOT NULL DEFAULT 'inter',
  font_size REAL NOT NULL DEFAULT 18,
  line_height REAL NOT NULL DEFAULT 1.65,
  column_width TEXT NOT NULL DEFAULT 'standard' CHECK (column_width IN ('cozy', 'standard', 'wide')),
  align TEXT NOT NULL DEFAULT 'left' CHECK (align IN ('left', 'center')),
  letter_spacing REAL NOT NULL DEFAULT 0,
  updated_at TEXT NOT NULL
)`,
			`INSERT INTO user_preferences_next (id, theme, font_family, font_size, line_height, column_width, align, letter_spacing, updated_at)
SELECT id, theme, font_family, font_size, line_height, column_width, align, letter_spacing, updated_at FROM user_preferences`,
			`DROP TABLE user_preferences`,
			`ALTER TABLE user_preferences_next RENAME TO user_preferences`,
		} {
			if _, err := tx.Exec(stmt); err != nil {
				return fmt.Errorf("relax font check: %w", err)
			}
		}
		return nil
	})
}

// rebuildFTSOnce rewrites items_fts so each row's FTS rowid matches items.rowid.
// Deletes can then target the rowid directly instead of scanning the unindexed item_id column.
func (s *Store) rebuildFTSOnce() error {
	const id = "fts_rowid_v1"
	var n int
	if err := s.SQL.QueryRow(`SELECT COUNT(*) FROM schema_migrations WHERE id = ?`, id).Scan(&n); err != nil {
		return err
	}
	if n > 0 {
		return nil
	}
	if err := s.withTx(func(tx *sql.Tx) error {
		if _, err := tx.Exec(`DELETE FROM items_fts`); err != nil {
			return err
		}
		rows, err := tx.Query(`SELECT id FROM items`)
		if err != nil {
			return err
		}
		var ids []string
		for rows.Next() {
			var itemID string
			if err := rows.Scan(&itemID); err != nil {
				rows.Close()
				return err
			}
			ids = append(ids, itemID)
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return err
		}
		for _, itemID := range ids {
			if err := reindexTx(tx, itemID); err != nil {
				return err
			}
		}
		_, err = tx.Exec(`INSERT INTO schema_migrations (id, applied_at) VALUES (?, ?)`, id, Now())
		return err
	}); err != nil {
		return fmt.Errorf("rebuild fts: %w", err)
	}
	return nil
}

// purgeYouTubeShorts deletes items whose canonical or action URL is a
// YouTube Short. items_fts is a standalone table, so those rows are removed
// by items.rowid. user_item_state and highlights follow items via ON DELETE CASCADE.
// The statement matches nothing on a clean database and is safe to repeat.
func (s *Store) purgeYouTubeShorts() error {
	const match = `canonical_url LIKE '%/shorts/%' OR action_url LIKE '%/shorts/%'`
	return s.withTx(func(tx *sql.Tx) error {
		if _, err := tx.Exec(`DELETE FROM items_fts WHERE rowid IN (SELECT rowid FROM items WHERE ` + match + `)`); err != nil {
			return fmt.Errorf("purge youtube shorts fts: %w", err)
		}
		if _, err := tx.Exec(`DELETE FROM items WHERE ` + match); err != nil {
			return fmt.Errorf("purge youtube shorts: %w", err)
		}
		return nil
	})
}

func (s *Store) addColumn(table, column, decl string) error {
	rows, err := s.SQL.Query(`PRAGMA table_info(` + table + `)`)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var cid int
		var name, ctype string
		var notNull, pk int
		var dflt sql.NullString
		if err := rows.Scan(&cid, &name, &ctype, &notNull, &dflt, &pk); err != nil {
			return err
		}
		if strings.EqualFold(name, column) {
			return nil
		}
	}
	if err := rows.Err(); err != nil {
		return err
	}
	_, err = s.SQL.Exec(`ALTER TABLE ` + table + ` ADD COLUMN ` + column + ` ` + decl)
	return err
}

func (s *Store) withTx(fn func(*sql.Tx) error) error {
	tx, err := s.SQL.Begin()
	if err != nil {
		return err
	}
	if err := fn(tx); err != nil {
		_ = tx.Rollback()
		return err
	}
	return tx.Commit()
}

func Now() string {
	return time.Now().UTC().Format(time.RFC3339Nano)
}

func NullString(v string) sql.NullString {
	v = strings.TrimSpace(v)
	if v == "" {
		return sql.NullString{}
	}
	return sql.NullString{String: v, Valid: true}
}

func StringOf(v sql.NullString) string {
	if !v.Valid {
		return ""
	}
	return v.String
}

func StringPtr(v sql.NullString) *string {
	if !v.Valid || strings.TrimSpace(v.String) == "" {
		return nil
	}
	s := v.String
	return &s
}

// dropOvercastLinks moves podcasts off the retired Overcast deep links:
// items and sources open in the reader (the show notes), overcast:// action
// URLs fall back to the episode page, and the stored Overcast keys go. Each
// statement matches nothing once it has run. The schema's CHECKs still allow
// 'deeplink' because SQLite cannot drop a CHECK in place.
func (s *Store) dropOvercastLinks() error {
	return s.withTx(func(tx *sql.Tx) error {
		for _, stmt := range []string{
			`UPDATE items SET open_mode = 'reader' WHERE open_mode = 'deeplink'`,
			`UPDATE items SET action_url = canonical_url WHERE action_url LIKE 'overcast:%'`,
			`UPDATE items SET metadata_json = json_remove(metadata_json, '$.overcastUrl', '$.overcastEpisodeUrl')
			 WHERE json_valid(metadata_json) AND (json_extract(metadata_json, '$.overcastUrl') IS NOT NULL OR json_extract(metadata_json, '$.overcastEpisodeUrl') IS NOT NULL)`,
			`UPDATE sources SET default_open_mode = 'reader' WHERE default_open_mode = 'deeplink'`,
			`UPDATE sources SET config_json = json_remove(config_json, '$.overcastUrl', '$.overcastId', '$.itunesId')
			 WHERE json_valid(config_json) AND (json_extract(config_json, '$.overcastUrl') IS NOT NULL OR json_extract(config_json, '$.overcastId') IS NOT NULL OR json_extract(config_json, '$.itunesId') IS NOT NULL)`,
		} {
			if _, err := tx.Exec(stmt); err != nil {
				return err
			}
		}
		return nil
	})
}
