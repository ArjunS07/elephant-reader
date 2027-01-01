package db

import (
	"database/sql"
	"time"
)

// changeGrace is how much newer a stored change must be to beat one that
// arrives late. Clients send a change's age, so its time here is off by as
// long as the request took; a device's own changes arrive in order and must
// never lose to each other over that. Requests time out after 30 seconds.
const changeGrace = time.Minute

// changeTime is when a change was made: at, or now if it is zero or ahead of
// the clock.
func changeTime(at time.Time) time.Time {
	now := time.Now().UTC()
	if at.IsZero() || at.After(now) {
		return now
	}
	return at.UTC()
}

// superseded reports whether a change made at a time lost to one stored since.
func superseded(at time.Time, stored string) bool {
	last, err := time.Parse(time.RFC3339Nano, stored)
	return err == nil && last.Sub(at) > changeGrace
}

// changeClock orders one change to an item's state against the changes
// already stored, part by part: the shelf (Later and Read, which exclude
// each other), the favorite, the trash and the reading position.
type changeClock struct {
	at    time.Time
	parts map[string]string
}

func newChangeClock(tx *sql.Tx, item string, at time.Time) (changeClock, error) {
	c := changeClock{at: changeTime(at), parts: map[string]string{}}
	rows, err := tx.Query(`SELECT part, changed_at FROM state_changes WHERE item_id = ?`, item)
	if err != nil {
		return c, err
	}
	defer rows.Close()
	for rows.Next() {
		var part, at string
		if err := rows.Scan(&part, &at); err != nil {
			return c, err
		}
		c.parts[part] = at
	}
	return c, rows.Err()
}

func (c changeClock) stamp() string { return c.at.Format(time.RFC3339Nano) }

func (c changeClock) stale(part string) bool { return superseded(c.at, c.parts[part]) }

func (c changeClock) record(tx *sql.Tx, item string, parts []string) error {
	for _, part := range parts {
		if last, err := time.Parse(time.RFC3339Nano, c.parts[part]); err == nil && last.After(c.at) {
			continue
		}
		if _, err := tx.Exec(`
INSERT INTO state_changes (item_id, part, changed_at) VALUES (?, ?, ?)
ON CONFLICT(item_id, part) DO UPDATE SET changed_at = excluded.changed_at
`, item, part, c.stamp()); err != nil {
			return err
		}
	}
	return nil
}
