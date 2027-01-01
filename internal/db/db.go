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
	if err := s.dropOvercastLinksOnce(); err != nil {
		return err
	}
	if err := s.seedFoldersOnce(); err != nil {
		return err
	}
	if err := s.sourcesByFormatOnce(); err != nil {
		return err
	}
	if err := s.hnInReaderOnce(); err != nil {
		return err
	}
	return s.foldersByFormatOnce()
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

// once runs a data migration a single time and records that it ran. The
// machine starts each time someone opens the app after a pause, so a
// migration that runs on every start is a wait on every start.
func (s *Store) once(id string, fn func(*sql.Tx) error) error {
	if done, err := s.ran(id); done || err != nil {
		return err
	}
	return s.withTx(func(tx *sql.Tx) error {
		if err := fn(tx); err != nil {
			return err
		}
		_, err := tx.Exec(`INSERT INTO schema_migrations (id, applied_at) VALUES (?, ?)`, id, Now())
		return err
	})
}

// Once is once for a migration outside this package, which uses the Store.
func (s *Store) Once(id string, fn func() error) error {
	if done, err := s.ran(id); done || err != nil {
		return err
	}
	if err := fn(); err != nil {
		return err
	}
	_, err := s.SQL.Exec(`INSERT INTO schema_migrations (id, applied_at) VALUES (?, ?)`, id, Now())
	return err
}

func (s *Store) ran(id string) (bool, error) {
	var n int
	err := s.SQL.QueryRow(`SELECT COUNT(*) FROM schema_migrations WHERE id = ?`, id).Scan(&n)
	return n > 0, err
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

// dropOvercastLinksOnce moves podcasts off the retired Overcast deep links:
// items and sources open in the reader (the show notes), overcast:// action
// URLs fall back to the episode page, and the stored Overcast keys go. It
// reads every item, so it must not run on each wake. The schema's CHECKs
// still allow 'deeplink' because SQLite cannot drop a CHECK in place.
func (s *Store) dropOvercastLinksOnce() error {
	return s.once("drop_overcast_links_v1", func(tx *sql.Tx) error {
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

// hnInReaderOnce opens Hacker News stories in the reader, which fetches the
// linked article on first open. Before, they opened on the web. Text posts
// (Ask HN), whose link is the discussion, still do.
func (s *Store) hnInReaderOnce() error {
	return s.once("hn_in_reader_v1", func(tx *sql.Tx) error {
		for _, stmt := range []string{
			`UPDATE sources SET default_open_mode = 'reader' WHERE source_type = 'hn' AND default_open_mode = 'external'`,
			`UPDATE items SET open_mode = 'reader'
			 WHERE open_mode = 'external' AND IFNULL(content_markdown, '') = ''
			   AND json_valid(metadata_json) AND json_extract(metadata_json, '$.kind') = 'hn'
			   AND canonical_url != IFNULL(discussion_url, '')`,
		} {
			if _, err := tx.Exec(stmt); err != nil {
				return err
			}
		}
		return nil
	})
}
