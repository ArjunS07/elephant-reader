CREATE TABLE IF NOT EXISTS sources (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  source_type TEXT NOT NULL CHECK (source_type IN ('rss', 'newsletter', 'youtube', 'hn', 'papers', 'podcast', 'snapshot', 'manual')),
  folder TEXT NOT NULL,
  default_open_mode TEXT NOT NULL CHECK (default_open_mode IN ('reader', 'external', 'deeplink')),
  default_queue TEXT NOT NULL CHECK (default_queue IN ('feed', 'later')),
  feed_url TEXT,
  email_alias TEXT,
  config_json TEXT NOT NULL DEFAULT '{}',
  enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
  last_fetched_at TEXT,
  etag TEXT,
  last_modified TEXT,
  last_error TEXT,
  last_status TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE UNIQUE INDEX IF NOT EXISTS sources_email_alias
  ON sources(email_alias)
  WHERE email_alias IS NOT NULL AND email_alias != '';

CREATE TABLE IF NOT EXISTS items (
  id TEXT PRIMARY KEY,
  source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
  external_id TEXT NOT NULL,
  canonical_url TEXT NOT NULL,
  discussion_url TEXT,
  title TEXT NOT NULL,
  author TEXT NOT NULL DEFAULT '',
  published_at TEXT NOT NULL,
  published_day TEXT NOT NULL,
  open_mode TEXT NOT NULL CHECK (open_mode IN ('reader', 'external', 'deeplink')),
  action_url TEXT NOT NULL,
  content_markdown TEXT,
  plain_text TEXT NOT NULL DEFAULT '',
  excerpt TEXT,
  metadata_json TEXT NOT NULL DEFAULT '{}',
  content_hash TEXT,
  url_key TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  UNIQUE (source_id, external_id)
);

-- canonical_url is NOT globally unique: episodes often share a show URL, and
-- the same link can appear in more than one source (HN and a digest).
-- Identity is (source_id, external_id). This index only speeds same-source URL lookups.
CREATE INDEX IF NOT EXISTS items_source_canonical ON items(source_id, canonical_url);
CREATE INDEX IF NOT EXISTS items_published_day ON items(published_day);
CREATE INDEX IF NOT EXISTS items_url_key ON items(url_key) WHERE url_key IS NOT NULL;

CREATE TABLE IF NOT EXISTS user_item_state (
  item_id TEXT PRIMARY KEY REFERENCES items(id) ON DELETE CASCADE,
  in_later INTEGER NOT NULL DEFAULT 0 CHECK (in_later IN (0, 1)),
  saved_at TEXT,
  read_at TEXT,
  read_progress REAL NOT NULL DEFAULT 0 CHECK (read_progress >= 0 AND read_progress <= 1),
  favorited_at TEXT,
  trashed_at TEXT,
  updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS state_later ON user_item_state(in_later, read_at, saved_at);
CREATE INDEX IF NOT EXISTS state_read ON user_item_state(read_at);
-- Partial, so each holds only the rows it finds.
CREATE INDEX IF NOT EXISTS state_favorited ON user_item_state(favorited_at) WHERE favorited_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS state_trashed ON user_item_state(trashed_at) WHERE trashed_at IS NOT NULL;

CREATE TABLE IF NOT EXISTS highlights (
  id TEXT PRIMARY KEY,
  item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  quote TEXT NOT NULL,
  prefix TEXT NOT NULL DEFAULT '',
  suffix TEXT NOT NULL DEFAULT '',
  note TEXT NOT NULL DEFAULT '',
  color TEXT NOT NULL DEFAULT 'amber',
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS highlights_item ON highlights(item_id);

CREATE TABLE IF NOT EXISTS user_preferences (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  -- No CHECK on theme or font: model.ValidTheme and model.ValidFont decide,
  -- so adding one needs no migration.
  theme TEXT NOT NULL DEFAULT 'warm',
  font_family TEXT NOT NULL DEFAULT 'inter',
  font_size REAL NOT NULL DEFAULT 18,
  line_height REAL NOT NULL DEFAULT 1.65,
  column_width TEXT NOT NULL DEFAULT 'standard' CHECK (column_width IN ('cozy', 'standard', 'wide')),
  align TEXT NOT NULL DEFAULT 'left' CHECK (align IN ('left', 'center')),
  -- Extra space between letters in the reader, in em.
  letter_spacing REAL NOT NULL DEFAULT 0,
  updated_at TEXT NOT NULL
);

INSERT OR IGNORE INTO user_preferences (
  id, theme, font_family, font_size, line_height, column_width, align, updated_at
) VALUES (
  1, 'warm', 'inter', 18, 1.65, 'standard', 'left', '1970-01-01T00:00:00Z'
);

CREATE TABLE IF NOT EXISTS schema_migrations (
  id TEXT PRIMARY KEY,
  applied_at TEXT NOT NULL
);

CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
  item_id UNINDEXED,
  title,
  author,
  plain_text,
  metadata_text,
  highlights_text,
  tokenize = 'porter unicode61'
);

-- One topic vector per item and model, for the feed ranker. vector is
-- little-endian float32, unit length.
CREATE TABLE IF NOT EXISTS item_embeddings (
  item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  model TEXT NOT NULL,
  vector BLOB NOT NULL,
  created_at TEXT NOT NULL,
  PRIMARY KEY (item_id, model)
);

-- Tokens sent to the embeddings API per calendar month (YYYY-MM), so the
-- monthly budget holds across restarts.
CREATE TABLE IF NOT EXISTS embedding_usage (
  month TEXT PRIMARY KEY,
  tokens INTEGER NOT NULL DEFAULT 0
);

-- Folders are feeds. A folder holds the items its rules admit (item_folders).
-- Inbox is the one folder that always exists.
CREATE TABLE IF NOT EXISTS folders (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL UNIQUE,
  position INTEGER NOT NULL DEFAULT 0,
  is_inbox INTEGER NOT NULL DEFAULT 0 CHECK (is_inbox IN (0, 1)),
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE UNIQUE INDEX IF NOT EXISTS folders_one_inbox ON folders(is_inbox) WHERE is_inbox = 1;

-- A rule sends one source, or every source of a type, into a folder. A
-- source rule overrides a type rule in the same folder. cap_count NULL means
-- no cap and 0 excludes; a type rule's cap is shared by the whole type.
CREATE TABLE IF NOT EXISTS folder_rules (
  id TEXT PRIMARY KEY,
  folder_id TEXT NOT NULL REFERENCES folders(id) ON DELETE CASCADE,
  match TEXT NOT NULL CHECK (match IN ('source', 'type')),
  match_value TEXT NOT NULL,
  cap_count INTEGER CHECK (cap_count IS NULL OR cap_count >= 0),
  cap_period TEXT NOT NULL DEFAULT 'day' CHECK (cap_period IN ('day', 'week')),
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  UNIQUE (folder_id, match, match_value)
);

-- Stored membership. published_day is copied from items so a folder's day
-- view and calendar counts are one range read on folder_items_day.
CREATE TABLE IF NOT EXISTS item_folders (
  folder_id TEXT NOT NULL REFERENCES folders(id) ON DELETE CASCADE,
  item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  published_day TEXT NOT NULL,
  period TEXT NOT NULL,
  score REAL NOT NULL DEFAULT 0,
  admitted_at TEXT NOT NULL,
  pinned_at TEXT,
  PRIMARY KEY (folder_id, item_id)
);

CREATE INDEX IF NOT EXISTS folder_items_day ON item_folders(folder_id, published_day);
CREATE INDEX IF NOT EXISTS folder_items_item ON item_folders(item_id);

-- Answers from the feed tuning page: two orderings of one day, the knob
-- settings and slate features behind each, and which one was preferred.
CREATE TABLE IF NOT EXISTS tuning_choices (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  day TEXT NOT NULL,
  knobs_a TEXT NOT NULL,
  knobs_b TEXT NOT NULL,
  features_a TEXT NOT NULL,
  features_b TEXT NOT NULL,
  items_a TEXT NOT NULL,
  items_b TEXT NOT NULL,
  choice TEXT NOT NULL CHECK (choice IN ('a', 'b', 'same')),
  ms INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL
);

-- The fitted ranker settings the Mixed feed uses. One row; absent means
-- the hand-set defaults.
CREATE TABLE IF NOT EXISTS ranker_settings (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  knobs TEXT NOT NULL,
  weights TEXT NOT NULL,
  choices INTEGER NOT NULL,
  fitted_at TEXT NOT NULL
);

-- One-on-one picks from /tune: of two items, the one you'd rather read.
-- They lift the winner's source and add the winner to your taste.
CREATE TABLE IF NOT EXISTS item_picks (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  winner_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  loser_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  ms INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS item_picks_created ON item_picks(created_at);
