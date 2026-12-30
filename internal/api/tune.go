package api

import (
	"encoding/json"
	"io"
	"math"
	"math/rand"
	"net/http"
	"sort"
	"time"

	"elephant/internal/db"
	"elephant/internal/model"
	"elephant/internal/rank"
)

const (
	// tuneTarget is how many mix rounds the page asks for.
	tuneTarget = 20
	// tuneMinItems skips days too thin to show two different slates.
	tuneMinItems = 24
	// tuneDays bounds how far back pairs and the fit look.
	tuneDays = 30
	// fitDays is how many recent days the settings search scores on.
	fitDays = 8
)

type tuneItem struct {
	ID          string `json:"id"`
	Title       string `json:"title"`
	Source      string `json:"source"`
	SourceType  string `json:"sourceType"`
	Points      *int   `json:"points,omitempty"`
	PublishedAt string `json:"publishedAt"`
}

type tuneSlate struct {
	Knobs    rank.Knobs `json:"knobs"`
	Features []float64  `json:"features"`
	Items    []tuneItem `json:"items"`
}

// tuneDayList returns recent days with enough items, newest first.
func (s *Server) tuneDayList() ([]string, error) {
	counts, err := s.Store.Counts("", "")
	if err != nil {
		return nil, err
	}
	var days []string
	for day, n := range counts {
		if n >= tuneMinItems {
			days = append(days, day)
		}
	}
	sort.Sort(sort.Reverse(sort.StringSlice(days)))
	return days[:min(len(days), tuneDays)], nil
}

// tunePair serves two orderings of one recent day that differ in one or
// two ranker knobs, around the current settings.
func (s *Server) tunePair(w http.ResponseWriter, r *http.Request) {
	days, err := s.tuneDayList()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	if len(days) == 0 {
		writeError(w, http.StatusConflict, "no day has enough items to compare yet")
		return
	}
	rng := rand.New(rand.NewSource(time.Now().UnixNano()))
	day := days[rng.Intn(len(days))]
	rows, err := s.Store.DayItems(day, "", "")
	if err != nil {
		writeStoreError(w, err)
		return
	}
	d, err := s.day(rows)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	cands := d.Items
	center, err := s.knobs()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	var a, b rank.Knobs
	var changed []string
	var orderA, orderB []int
	// Retry until the two tops differ; some knob moves change nothing on a
	// given day.
	for try := 0; try < 8; try++ {
		a, b, changed = rank.Perturb(rng, center)
		orderA, orderB = rank.Order(cands, a.ParamsFor(d)), rank.Order(cands, b.ParamsFor(d))
		if !sameTop(orderA, orderB) {
			break
		}
	}
	count, err := s.Store.TuningChoiceCount()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"day":     day,
		"changed": changed,
		"a":       slate(rows, cands, a, orderA),
		"b":       slate(rows, cands, b, orderB),
		"count":   count,
		"target":  tuneTarget,
	})
}

func sameTop(a, b []int) bool {
	for i := 0; i < min(rank.SlateSize, len(a), len(b)); i++ {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func slate(rows []model.ItemRow, cands []rank.Candidate, k rank.Knobs, order []int) tuneSlate {
	out := tuneSlate{Knobs: k, Features: rank.Features(cands, order)}
	for _, i := range order[:min(rank.SlateSize, len(order))] {
		row := rows[i]
		item := tuneItem{ID: row.Item.ID, Title: row.Item.Title, Source: row.Source.Name, SourceType: row.Source.SourceType, PublishedAt: row.Item.PublishedAt}
		if row.Source.SourceType == "hn" {
			var meta struct {
				Points *int `json:"points"`
			}
			if json.Unmarshal(row.Item.Metadata, &meta) == nil {
				item.Points = meta.Points
			}
		}
		out.Items = append(out.Items, item)
	}
	return out
}

func (s *Server) tuneChoice(w http.ResponseWriter, r *http.Request) {
	var body db.TuningChoice
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&body); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	if body.Choice != "a" && body.Choice != "b" && body.Choice != "same" {
		writeError(w, http.StatusBadRequest, "choice must be a, b or same")
		return
	}
	if !validDay(body.Day) || len(body.FeaturesA) != len(rank.FeatureNames) || len(body.FeaturesB) != len(rank.FeatureNames) ||
		!json.Valid(body.KnobsA) || !json.Valid(body.KnobsB) {
		writeError(w, http.StatusBadRequest, "day, knobs and features must come from a pair")
		return
	}
	count, err := s.Store.AddTuningChoice(body)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"count": count, "target": tuneTarget})
}

type tuneStatus struct {
	// Picks counts one-on-one picks; Count counts mix rounds.
	Picks    int                `json:"picks"`
	Count    int                `json:"count"`
	Target   int                `json:"target"`
	Knobs    rank.Knobs         `json:"knobs"`
	Defaults rank.Knobs         `json:"defaults"`
	Weights  map[string]float64 `json:"weights,omitempty"`
	FittedAt string             `json:"fittedAt,omitempty"`
	// Agreement is the share of decided answers the fitted model agrees with.
	Agreement *float64 `json:"agreement,omitempty"`
	// Learned lists sources the feed lifts or lowers from your Read, Later
	// and Favorites and your more/less marks, highest first.
	Learned []map[string]any `json:"learned"`
}

func (s *Server) tuneStatus(w http.ResponseWriter, r *http.Request) {
	status, err := s.currentTuneStatus()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, status)
}

func (s *Server) currentTuneStatus() (tuneStatus, error) {
	count, err := s.Store.TuningChoiceCount()
	if err != nil {
		return tuneStatus{}, err
	}
	knobs, err := s.knobs()
	if err != nil {
		return tuneStatus{}, err
	}
	learned, err := s.learnedSummary()
	if err != nil {
		return tuneStatus{}, err
	}
	picks, err := s.Store.PickCount()
	if err != nil {
		return tuneStatus{}, err
	}
	status := tuneStatus{Picks: picks, Count: count, Target: tuneTarget, Knobs: knobs, Defaults: rank.DefaultKnobs(), Learned: learned}
	settings, err := s.Store.RankerSettings()
	if err != nil {
		return tuneStatus{}, err
	}
	if settings != nil {
		status.FittedAt = settings.FittedAt
		status.Weights = namedWeights(settings.Weights)
	}
	return status, nil
}

func namedWeights(w []float64) map[string]float64 {
	out := map[string]float64{}
	for i, name := range rank.FeatureNames {
		if i < len(w) {
			out[name] = math.Round(w[i]*100) / 100
		}
	}
	return out
}

// tuneFit fits slate preferences from every answer, searches for the
// settings whose orderings of recent days score best under them, and
// stores those for the Mixed feed.
func (s *Server) tuneFit(w http.ResponseWriter, r *http.Request) {
	stored, err := s.Store.TuningChoices()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	if len(stored) < 10 {
		writeError(w, http.StatusConflict, "answer at least 10 pairs before fitting")
		return
	}
	choices := make([]rank.Choice, 0, len(stored))
	for _, c := range stored {
		outcome := 0.5
		switch c.Choice {
		case "a":
			outcome = 1
		case "b":
			outcome = 0
		}
		choices = append(choices, rank.Choice{A: c.FeaturesA, B: c.FeaturesB, Outcome: outcome})
	}
	weights := rank.FitWeights(choices)
	agree, decided := 0, 0
	for _, c := range choices {
		if c.Outcome == 0.5 {
			continue
		}
		decided++
		if (rank.Utility(weights, c.A) > rank.Utility(weights, c.B)) == (c.Outcome == 1) {
			agree++
		}
	}
	dayList, err := s.tuneDayList()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	var days []rank.Day
	for _, day := range dayList[:min(fitDays, len(dayList))] {
		rows, err := s.Store.DayItems(day, "", "")
		if err != nil {
			writeStoreError(w, err)
			return
		}
		d, err := s.day(rows)
		if err != nil {
			writeStoreError(w, err)
			return
		}
		days = append(days, d)
	}
	center, err := s.knobs()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	rng := rand.New(rand.NewSource(time.Now().UnixNano()))
	best, _ := rank.Search(rng, days, weights, center, 150)
	knobsJSON, _ := json.Marshal(best)
	if err := s.Store.SaveRankerSettings(db.RankerSettings{Knobs: knobsJSON, Weights: weights, Choices: len(stored), FittedAt: db.Now()}); err != nil {
		writeStoreError(w, err)
		return
	}
	status, err := s.currentTuneStatus()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	if decided > 0 {
		a := math.Round(float64(agree)/float64(decided)*100) / 100
		status.Agreement = &a
	}
	writeJSON(w, http.StatusOK, status)
}

// tuneReset drops the fitted settings; the Mixed feed goes back to the
// defaults. Answers are kept.
func (s *Server) tuneReset(w http.ResponseWriter, r *http.Request) {
	if err := s.Store.ClearRankerSettings(); err != nil {
		writeStoreError(w, err)
		return
	}
	s.tuneStatus(w, r)
}
