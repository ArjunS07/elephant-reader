package db

import (
	"database/sql"
	"encoding/json"
	"errors"
)

// TuningChoice is one stored answer from the tuning page.
type TuningChoice struct {
	Day       string          `json:"day"`
	KnobsA    json.RawMessage `json:"knobsA"`
	KnobsB    json.RawMessage `json:"knobsB"`
	FeaturesA []float64       `json:"featuresA"`
	FeaturesB []float64       `json:"featuresB"`
	ItemsA    []string        `json:"itemsA"`
	ItemsB    []string        `json:"itemsB"`
	Choice    string          `json:"choice"`
	MS        int             `json:"ms"`
}

// RankerSettings are the fitted knobs and the weights they came from.
type RankerSettings struct {
	Knobs    json.RawMessage `json:"knobs"`
	Weights  []float64       `json:"weights"`
	Choices  int             `json:"choices"`
	FittedAt string          `json:"fittedAt"`
}

func (s *Store) AddTuningChoice(c TuningChoice) (int, error) {
	enc := func(v any) string { b, _ := json.Marshal(v); return string(b) }
	_, err := s.SQL.Exec(`INSERT INTO tuning_choices
(day, knobs_a, knobs_b, features_a, features_b, items_a, items_b, choice, ms, created_at)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		c.Day, string(c.KnobsA), string(c.KnobsB), enc(c.FeaturesA), enc(c.FeaturesB), enc(c.ItemsA), enc(c.ItemsB), c.Choice, c.MS, Now())
	if err != nil {
		return 0, err
	}
	return s.TuningChoiceCount()
}

func (s *Store) TuningChoiceCount() (int, error) {
	var n int
	err := s.SQL.QueryRow(`SELECT COUNT(*) FROM tuning_choices`).Scan(&n)
	return n, err
}

// TuningChoices returns every stored answer, oldest first.
func (s *Store) TuningChoices() ([]TuningChoice, error) {
	rows, err := s.SQL.Query(`SELECT day, knobs_a, knobs_b, features_a, features_b, items_a, items_b, choice, ms
FROM tuning_choices ORDER BY id`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []TuningChoice
	for rows.Next() {
		var c TuningChoice
		var ka, kb, fa, fb, ia, ib string
		if err := rows.Scan(&c.Day, &ka, &kb, &fa, &fb, &ia, &ib, &c.Choice, &c.MS); err != nil {
			return nil, err
		}
		c.KnobsA, c.KnobsB = json.RawMessage(ka), json.RawMessage(kb)
		if err := errors.Join(json.Unmarshal([]byte(fa), &c.FeaturesA), json.Unmarshal([]byte(fb), &c.FeaturesB),
			json.Unmarshal([]byte(ia), &c.ItemsA), json.Unmarshal([]byte(ib), &c.ItemsB)); err != nil {
			return nil, err
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

// RankerSettings returns the fitted settings, or nil when none are stored.
func (s *Store) RankerSettings() (*RankerSettings, error) {
	var r RankerSettings
	var knobs, weights string
	err := s.SQL.QueryRow(`SELECT knobs, weights, choices, fitted_at FROM ranker_settings WHERE id = 1`).Scan(&knobs, &weights, &r.Choices, &r.FittedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	r.Knobs = json.RawMessage(knobs)
	if err := json.Unmarshal([]byte(weights), &r.Weights); err != nil {
		return nil, err
	}
	return &r, nil
}

func (s *Store) SaveRankerSettings(r RankerSettings) error {
	weights, err := json.Marshal(r.Weights)
	if err != nil {
		return err
	}
	_, err = s.SQL.Exec(`INSERT INTO ranker_settings (id, knobs, weights, choices, fitted_at) VALUES (1, ?, ?, ?, ?)
ON CONFLICT (id) DO UPDATE SET knobs = excluded.knobs, weights = excluded.weights, choices = excluded.choices, fitted_at = excluded.fitted_at`,
		string(r.Knobs), string(weights), r.Choices, r.FittedAt)
	return err
}

// ClearRankerSettings returns the Mixed feed to the hand-set defaults.
func (s *Store) ClearRankerSettings() error {
	_, err := s.SQL.Exec(`DELETE FROM ranker_settings`)
	return err
}
