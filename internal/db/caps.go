package db

import (
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strings"
	"time"

	"elephant/internal/model"
	"elephant/internal/rank"
)

// closeGrace is how long after a day or week ends its capped membership can
// still change, so feeds that publish late still compete for the slots.
const closeGrace = 6 * time.Hour

// Rule is one row of folder_rules.
type Rule struct {
	ID        string
	FolderID  string
	Match     string
	Value     string
	CapCount  *int
	CapPeriod string
}

// span is one cap period as an inclusive range of published_day values.
type span struct{ start, end string }

// candidate is an item a capped rule could admit.
type candidate struct {
	id          string
	sourceType  string
	metadata    string
	publishedAt string
	day         string
	member      bool
	pinned      bool
}

// CapScore ranks the candidates for one rule and period; higher is better.
// It is HN points as a percentile, then recency. The ranker's base score
// replaces it once taste affinity exists.
var CapScore = func(cands []candidate) []float64 {
	n := len(cands)
	quality := make([]float64, n)
	var idx []int
	var points []float64
	for i, c := range cands {
		quality[i] = 0.5
		if c.sourceType != "hn" {
			continue
		}
		var meta struct {
			Points float64 `json:"points"`
		}
		if json.Unmarshal([]byte(c.metadata), &meta) == nil {
			idx = append(idx, i)
			points = append(points, meta.Points)
		}
	}
	for k, p := range rank.Percentiles(points) {
		quality[idx[k]] = p
	}
	byTime := make([]float64, n)
	for i, c := range cands {
		t, _ := time.Parse(time.RFC3339Nano, c.publishedAt)
		byTime[i] = float64(t.Unix())
	}
	recency := rank.Percentiles(byTime)
	out := make([]float64, n)
	for i := range cands {
		out[i] = quality[i] + 0.1*recency[i]
	}
	return out
}

// periodSpan is the cap period containing day.
func periodSpan(period, day string) (span, error) {
	if period != "week" {
		return span{day, day}, nil
	}
	t, err := time.Parse("2006-01-02", day)
	if err != nil {
		return span{}, err
	}
	back := (int(t.Weekday()) + 6) % 7 // days since Monday
	monday := t.AddDate(0, 0, -back)
	return span{monday.Format("2006-01-02"), monday.AddDate(0, 0, 6).Format("2006-01-02")}, nil
}

// openSpans are the periods whose membership may still change at now: the
// current one, and the previous one until closeGrace after it ended.
func (s *Store) openSpans(period string, now time.Time) []span {
	local := now.In(s.Loc)
	today := local.Format("2006-01-02")
	current, _ := periodSpan(period, today)
	out := []span{current}
	start, _ := time.ParseInLocation("2006-01-02", current.start, s.Loc)
	if local.Sub(start) < closeGrace {
		prevDay := start.AddDate(0, 0, -1).Format("2006-01-02")
		prev, _ := periodSpan(period, prevDay)
		out = append(out, prev)
	}
	return out
}

func (s *Store) openStart(now time.Time) string {
	start := ""
	for _, period := range []string{"day", "week"} {
		for _, sp := range s.openSpans(period, now) {
			if start == "" || sp.start < start {
				start = sp.start
			}
		}
	}
	return start
}

type rowsQuery interface {
	Query(query string, args ...any) (*sql.Rows, error)
}

func rulesTx(q rowsQuery, folderID string) ([]Rule, error) {
	query := `SELECT id, folder_id, match, match_value, cap_count, cap_period FROM folder_rules`
	var args []any
	if folderID != "" {
		query += ` WHERE folder_id = ?`
		args = append(args, folderID)
	}
	rows, err := q.Query(query+` ORDER BY folder_id, match DESC, match_value`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Rule
	for rows.Next() {
		var r Rule
		var capCount sql.NullInt64
		if err := rows.Scan(&r.ID, &r.FolderID, &r.Match, &r.Value, &capCount, &r.CapPeriod); err != nil {
			return nil, err
		}
		if capCount.Valid {
			n := int(capCount.Int64)
			r.CapCount = &n
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

// admitRuleTx applies a capped rule to one period. Members you have seen or
// acted on stay; the free slots go to the best-scoring other candidates, and
// unseen members that lost their slot leave.
func admitRuleTx(tx *sql.Tx, r Rule, sp span, now string) error {
	if r.CapCount == nil {
		return nil
	}
	rows, err := tx.Query(`
SELECT i.id, src.source_type, i.metadata_json, i.published_at, i.published_day,
  f.item_id IS NOT NULL,
  f.item_id IS NOT NULL AND (
    f.pinned_at IS NOT NULL OR st.read_at IS NOT NULL OR IFNULL(st.in_later, 0) = 1
    OR st.favorited_at IS NOT NULL OR st.trashed_at IS NOT NULL OR IFNULL(st.read_progress, 0) > 0
    OR EXISTS (SELECT 1 FROM highlights h WHERE h.item_id = i.id)
  )
FROM items i
JOIN sources src ON src.id = i.source_id
`+matchingRules+`
LEFT JOIN item_folders f ON f.item_id = i.id AND f.folder_id = r.folder_id
LEFT JOIN user_item_state st ON st.item_id = i.id
WHERE r.id = ? AND src.enabled = 1 AND i.published_day BETWEEN ? AND ?
ORDER BY i.id`, r.ID, sp.start, sp.end)
	if err != nil {
		return err
	}
	var cands []candidate
	for rows.Next() {
		var c candidate
		if err := rows.Scan(&c.id, &c.sourceType, &c.metadata, &c.publishedAt, &c.day, &c.member, &c.pinned); err != nil {
			rows.Close()
			return err
		}
		cands = append(cands, c)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return err
	}
	if len(cands) == 0 {
		return nil
	}
	scores := CapScore(cands)
	free := *r.CapCount
	var open []int
	for i, c := range cands {
		if c.pinned {
			free--
		} else {
			open = append(open, i)
		}
	}
	sort.SliceStable(open, func(a, b int) bool { return scores[open[a]] > scores[open[b]] })
	for k, i := range open {
		c := cands[i]
		keep := k < free
		switch {
		case keep && !c.member:
			if _, err := tx.Exec(`
INSERT INTO item_folders (folder_id, item_id, published_day, period, score, admitted_at)
VALUES (?, ?, ?, ?, ?, ?)
ON CONFLICT (folder_id, item_id) DO UPDATE SET score = excluded.score`,
				r.FolderID, c.id, c.day, sp.start, scores[i], now); err != nil {
				return err
			}
		case keep:
			if _, err := tx.Exec(`UPDATE item_folders SET score = ? WHERE folder_id = ? AND item_id = ?`, scores[i], r.FolderID, c.id); err != nil {
				return err
			}
		case c.member:
			if _, err := tx.Exec(`DELETE FROM item_folders WHERE folder_id = ? AND item_id = ? AND pinned_at IS NULL`, r.FolderID, c.id); err != nil {
				return err
			}
		}
	}
	return nil
}

// AdmitOpen applies every capped rule to its open periods. It runs after a
// sync and after items arrive by the API, never per item.
func (s *Store) AdmitOpen(now time.Time) error {
	return s.withTx(func(tx *sql.Tx) error {
		rules, err := rulesTx(tx, "")
		if err != nil {
			return err
		}
		stamp := now.UTC().Format(time.RFC3339Nano)
		for _, r := range rules {
			if r.CapCount == nil {
				continue
			}
			for _, sp := range s.openSpans(r.CapPeriod, now) {
				if err := admitRuleTx(tx, r, sp, stamp); err != nil {
					return fmt.Errorf("admit %s: %w", r.ID, err)
				}
			}
		}
		return nil
	})
}

// PinSeen marks items the folder has shown, so a cap never takes them back.
func (s *Store) PinSeen(folderID string, ids []string) error {
	if len(ids) == 0 {
		return nil
	}
	return s.withTx(func(tx *sql.Tx) error {
		now := Now()
		for _, id := range ids {
			if _, err := tx.Exec(`UPDATE item_folders SET pinned_at = ? WHERE folder_id = ? AND item_id = ? AND pinned_at IS NULL`, now, folderID, id); err != nil {
				return err
			}
		}
		return nil
	})
}

// ErrInvalidRule is returned for a rule that names no source or type, has a
// negative cap or an unknown period, or repeats another rule's match.
var ErrInvalidRule = errors.New("invalid folder rule")

func ruleKey(r model.FolderRule) string { return r.Match + "\x00" + r.Value }

func validateRules(q rowQuery, rules []model.FolderRule) error {
	seen := map[string]bool{}
	for _, r := range rules {
		if seen[ruleKey(r)] {
			return fmt.Errorf("%w: %s %s appears twice", ErrInvalidRule, r.Match, r.Value)
		}
		seen[ruleKey(r)] = true
		switch r.Match {
		case "type":
			if !model.ValidSourceType(r.Value) {
				return fmt.Errorf("%w: unknown source type %q", ErrInvalidRule, r.Value)
			}
		case "source":
			var n int
			if err := q.QueryRow(`SELECT COUNT(*) FROM sources WHERE id = ?`, r.Value).Scan(&n); err != nil {
				return err
			}
			if n == 0 {
				return fmt.Errorf("%w: unknown source %q", ErrInvalidRule, r.Value)
			}
		default:
			return fmt.Errorf("%w: match must be source or type", ErrInvalidRule)
		}
		if r.CapCount != nil && *r.CapCount < 0 {
			return fmt.Errorf("%w: cap must be 0 or more", ErrInvalidRule)
		}
		if r.CapPeriod != "" && r.CapPeriod != "day" && r.CapPeriod != "week" {
			return fmt.Errorf("%w: period must be day or week", ErrInvalidRule)
		}
	}
	return nil
}

// FolderRules lists a folder's rules.
func (s *Store) FolderRules(folderID string) ([]model.FolderRule, error) {
	if ok, err := s.FolderExists(folderID); err != nil || !ok {
		if err == nil {
			err = ErrNotFound
		}
		return nil, err
	}
	rules, err := rulesTx(s.SQL, folderID)
	if err != nil {
		return nil, err
	}
	out := make([]model.FolderRule, 0, len(rules))
	for _, r := range rules {
		out = append(out, model.FolderRule{Match: r.Match, Value: r.Value, CapCount: r.CapCount, CapPeriod: r.CapPeriod})
	}
	return out, nil
}

// SetFolderRules replaces a folder's rules and rebuilds its membership:
//   - items that no longer match any rule leave the folder, in every period
//   - uncapped rules hold every matching item, history included
//   - a new capped rule is applied to every period, so a new folder has a past
//   - a changed capped rule is applied to open periods only; past days keep
//     what they showed, and items you've seen stay
func (s *Store) SetFolderRules(folderID string, rules []model.FolderRule, now time.Time) error {
	if ok, err := s.FolderExists(folderID); err != nil || !ok {
		if err == nil {
			err = ErrNotFound
		}
		return err
	}
	if err := validateRules(s.SQL, rules); err != nil {
		return err
	}
	return s.withTx(func(tx *sql.Tx) error {
		old, err := rulesTx(tx, folderID)
		if err != nil {
			return err
		}
		existed := map[string]bool{}
		for _, r := range old {
			existed[r.Match+"\x00"+r.Value] = true
		}
		stamp := now.UTC().Format(time.RFC3339Nano)
		if _, err := tx.Exec(`DELETE FROM folder_rules WHERE folder_id = ?`, folderID); err != nil {
			return err
		}
		for _, r := range rules {
			period := r.CapPeriod
			if period == "" {
				period = "day"
			}
			var capCount any
			if r.CapCount != nil {
				capCount = *r.CapCount
			}
			id := "rule_" + strings.TrimPrefix(folderID, "fld_") + "_" + r.Match + "_" + r.Value
			if _, err := tx.Exec(`
INSERT INTO folder_rules (id, folder_id, match, match_value, cap_count, cap_period, created_at, updated_at)
VALUES (?, ?, ?, ?, ?, ?, ?, ?)`, id, folderID, r.Match, r.Value, capCount, period, stamp, stamp); err != nil {
				return err
			}
		}
		// Items no rule matches any more, or that a cap of 0 now excludes.
		if _, err := tx.Exec(`
DELETE FROM item_folders
WHERE folder_id = ? AND item_id NOT IN (
  SELECT i.id FROM items i
  JOIN sources src ON src.id = i.source_id
  `+matchingRules+`
  WHERE r.folder_id = ? AND (r.cap_count IS NULL OR r.cap_count > 0)
)`, folderID, folderID); err != nil {
			return err
		}
		if _, err := tx.Exec(`
INSERT OR IGNORE INTO item_folders (folder_id, item_id, published_day, period, score, admitted_at)
SELECT r.folder_id, i.id, i.published_day, i.published_day, 0, ?
FROM items i
JOIN sources src ON src.id = i.source_id
`+matchingRules+`
WHERE r.folder_id = ? AND r.cap_count IS NULL`, stamp, folderID); err != nil {
			return err
		}
		current, err := rulesTx(tx, folderID)
		if err != nil {
			return err
		}
		for _, r := range current {
			if r.CapCount == nil {
				continue
			}
			spans := s.openSpans(r.CapPeriod, now)
			if !existed[r.Match+"\x00"+r.Value] {
				if spans, err = historySpans(tx, r); err != nil {
					return err
				}
			}
			for _, sp := range spans {
				if err := admitRuleTx(tx, r, sp, stamp); err != nil {
					return err
				}
			}
		}
		return nil
	})
}

// historySpans is every period in which the rule matches an item.
func historySpans(tx *sql.Tx, r Rule) ([]span, error) {
	rows, err := tx.Query(`
SELECT DISTINCT i.published_day FROM items i
JOIN sources src ON src.id = i.source_id
`+matchingRules+`
WHERE r.id = ?`, r.ID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	seen := map[span]bool{}
	var out []span
	for rows.Next() {
		var day string
		if err := rows.Scan(&day); err != nil {
			return nil, err
		}
		sp, err := periodSpan(r.CapPeriod, day)
		if err != nil {
			return nil, err
		}
		if !seen[sp] {
			seen[sp] = true
			out = append(out, sp)
		}
	}
	return out, rows.Err()
}

// PreviewItem is one item a preview would put in the folder.
type PreviewItem struct {
	ID         string `json:"id"`
	Title      string `json:"title"`
	SourceName string `json:"sourceName"`
}

// Preview is what a folder would have held over recent days under a set of
// rules, ignoring what you've seen. Nothing is written.
type Preview struct {
	Days      map[string]int `json:"days"`
	PerDay    float64        `json:"perDay"`
	Min       int            `json:"min"`
	Max       int            `json:"max"`
	SampleDay string         `json:"sampleDay"`
	Sample    []PreviewItem  `json:"sample"`
}

// PreviewRules replays the rules over the days days before today.
func (s *Store) PreviewRules(rules []model.FolderRule, days int, now time.Time) (Preview, error) {
	if err := validateRules(s.SQL, rules); err != nil {
		return Preview{}, err
	}
	local := now.In(s.Loc)
	last := local.AddDate(0, 0, -1).Format("2006-01-02")
	first := local.AddDate(0, 0, -days).Format("2006-01-02")
	bySource := map[string]model.FolderRule{}
	byType := map[string]model.FolderRule{}
	for _, r := range rules {
		if r.CapPeriod == "" {
			r.CapPeriod = "day"
		}
		if r.Match == "source" {
			bySource[r.Value] = r
		} else {
			byType[r.Value] = r
		}
	}
	rows, err := s.SQL.Query(`
SELECT i.id, i.title, src.id, src.name, src.source_type, i.metadata_json, i.published_at, i.published_day
FROM items i JOIN sources src ON src.id = i.source_id
WHERE src.enabled = 1 AND i.published_day BETWEEN ? AND ?
ORDER BY i.published_at DESC, i.id DESC`, first, last)
	if err != nil {
		return Preview{}, err
	}
	type entry struct {
		c     candidate
		title string
		src   string
	}
	groups := map[string][]entry{}
	caps := map[string]model.FolderRule{}
	var included []entry
	for rows.Next() {
		var e entry
		var sourceID string
		if err := rows.Scan(&e.c.id, &e.title, &sourceID, &e.src, &e.c.sourceType, &e.c.metadata, &e.c.publishedAt, &e.c.day); err != nil {
			rows.Close()
			return Preview{}, err
		}
		r, ok := bySource[sourceID]
		if !ok {
			r, ok = byType[e.c.sourceType]
		}
		if !ok {
			continue
		}
		if r.CapCount == nil {
			included = append(included, e)
			continue
		}
		sp, err := periodSpan(r.CapPeriod, e.c.day)
		if err != nil {
			rows.Close()
			return Preview{}, err
		}
		key := ruleKey(r) + "\x00" + sp.start
		groups[key] = append(groups[key], e)
		caps[key] = r
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return Preview{}, err
	}
	for key, group := range groups {
		cands := make([]candidate, len(group))
		for i, e := range group {
			cands[i] = e.c
		}
		scores := CapScore(cands)
		order := make([]int, len(group))
		for i := range order {
			order[i] = i
		}
		sort.SliceStable(order, func(a, b int) bool { return scores[order[a]] > scores[order[b]] })
		for k, i := range order {
			if k >= *caps[key].CapCount {
				break
			}
			included = append(included, group[i])
		}
	}
	out := Preview{Days: map[string]int{}, SampleDay: last, Sample: []PreviewItem{}}
	for d := 0; d < days; d++ {
		out.Days[local.AddDate(0, 0, -days+d).Format("2006-01-02")] = 0
	}
	sort.SliceStable(included, func(a, b int) bool { return included[a].c.publishedAt > included[b].c.publishedAt })
	for _, e := range included {
		out.Days[e.c.day]++
		if e.c.day == last {
			out.Sample = append(out.Sample, PreviewItem{ID: e.c.id, Title: e.title, SourceName: e.src})
		}
	}
	total := 0
	out.Min = -1
	for _, n := range out.Days {
		total += n
		if out.Min < 0 || n < out.Min {
			out.Min = n
		}
		out.Max = max(out.Max, n)
	}
	if days > 0 {
		out.PerDay = float64(total) / float64(days)
	}
	return out, nil
}
