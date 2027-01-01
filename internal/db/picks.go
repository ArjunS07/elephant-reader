package db

import (
	"time"
	"unicode"
)

// AddPick stores a one-on-one pick and returns how many there are.
func (s *Store) AddPick(winner, loser string, ms int) (int, error) {
	if _, err := s.SQL.Exec(`INSERT INTO item_picks (winner_id, loser_id, ms, created_at) VALUES (?, ?, ?, ?)`, winner, loser, ms, Now()); err != nil {
		return 0, err
	}
	return s.PickCount()
}

// PickCount is how many one-on-one picks you have made.
func (s *Store) PickCount() (int, error) {
	var n int
	err := s.SQL.QueryRow(`SELECT COUNT(*) FROM item_picks`).Scan(&n)
	return n, err
}

// SourcePicks is a source's wins and losses in picks, decayed by age.
type SourcePicks struct {
	Wins   float64
	Losses float64
}

// PicksBySource totals picks per source over the last 180 days, each
// halving in weight every tasteHalfLife.
func (s *Store) PicksBySource(now time.Time) (map[string]SourcePicks, error) {
	since := now.Add(-180 * 24 * time.Hour).UTC().Format(time.RFC3339)
	rows, err := s.SQL.Query(`
SELECT w.source_id, l.source_id, p.created_at
FROM item_picks p JOIN items w ON w.id = p.winner_id JOIN items l ON l.id = p.loser_id
WHERE p.created_at >= ?`, since)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]SourcePicks{}
	for rows.Next() {
		var winner, loser, created string
		if err := rows.Scan(&winner, &loser, &created); err != nil {
			return nil, err
		}
		decay := 1.0
		if t, err := time.Parse(time.RFC3339, created); err == nil {
			decay = halfLife(now.Sub(t))
		}
		w, l := out[winner], out[loser]
		w.Wins += decay
		out[winner] = w
		l.Losses += decay
		out[loser] = l
	}
	return out, rows.Err()
}

// PickCandidate is an item that can be shown in a one-on-one pick.
type PickCandidate struct {
	ID       string
	SourceID string
}

// PickCandidates returns items published since the given time that you
// haven't acted on or seen in a pick, so each pick asks something new.
// Items whose title says nothing, such as ".", are left out.
func (s *Store) PickCandidates(since time.Time) ([]PickCandidate, error) {
	rows, err := s.SQL.Query(`
SELECT i.id, i.source_id, i.title FROM items i
JOIN sources src ON src.id = i.source_id AND src.enabled = 1
LEFT JOIN user_item_state st ON st.item_id = i.id
WHERE i.published_at >= ?
  AND st.trashed_at IS NULL AND st.favorited_at IS NULL AND IFNULL(st.in_later, 0) = 0 AND st.read_at IS NULL
  AND i.id NOT IN (SELECT winner_id FROM item_picks UNION SELECT loser_id FROM item_picks)`, since.UTC().Format(time.RFC3339))
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []PickCandidate
	for rows.Next() {
		var c PickCandidate
		var title string
		if err := rows.Scan(&c.ID, &c.SourceID, &title); err != nil {
			return nil, err
		}
		if pickable(title) {
			out = append(out, c)
		}
	}
	return out, rows.Err()
}

// pickable reports whether a title has enough to judge: at least three
// letters or digits.
func pickable(title string) bool {
	n := 0
	for _, r := range title {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			if n++; n >= 3 {
				return true
			}
		}
	}
	return false
}
