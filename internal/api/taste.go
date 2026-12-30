package api

import (
	"math"
	"sort"
	"sync"
	"time"

	"elephant/internal/db"
	"elephant/internal/model"
	"elephant/internal/rank"
)

const (
	// tasteWeight is how much topic affinity lifts an item: about as much
	// as being the newest item of the day.
	tasteWeight = 0.8
	// tasteItems is how many engaged items make up your taste.
	tasteItems = 300
	// engagementPrior pulls sources with little history toward the average
	// rate, as if each had this many items at that rate.
	engagementPrior = 10.0
	// learnedLimit and preferenceWeight bound the per-source weights.
	learnedLimit     = 0.5
	preferenceWeight = 0.6
	tasteTTL         = 10 * time.Minute
)

// tasteCache holds what the feed learns from your Read, Later and
// Favorites. It is rebuilt at most every tasteTTL.
type tasteCache struct {
	mu      sync.Mutex
	at      time.Time
	learned map[string]float64
	items   []db.TasteItem
}

func (s *Server) taste() (map[string]float64, []db.TasteItem, error) {
	s.tasteState.mu.Lock()
	defer s.tasteState.mu.Unlock()
	if time.Since(s.tasteState.at) < tasteTTL && s.tasteState.learned != nil {
		return s.tasteState.learned, s.tasteState.items, nil
	}
	engagement, err := s.Store.Engagement(time.Now())
	if err != nil {
		return nil, nil, err
	}
	items, err := s.Store.TasteItems(tasteItems)
	if err != nil {
		return nil, nil, err
	}
	picks, err := s.Store.PicksBySource(time.Now())
	if err != nil {
		return nil, nil, err
	}
	learned := learnedWeights(engagement)
	for src, p := range picks {
		learned[src] += pickLimit * (p.Wins - p.Losses) / (p.Wins + p.Losses + pickPrior)
	}
	s.tasteState.learned = learned
	s.tasteState.items = items
	s.tasteState.at = time.Now()
	return s.tasteState.learned, items, nil
}

// forgetTaste makes the next ranking rebuild what it learned, so a pick
// shows up at once.
func (s *Server) forgetTaste() {
	s.tasteState.mu.Lock()
	s.tasteState.at = time.Time{}
	s.tasteState.mu.Unlock()
}

// learnedWeights turns per-source engagement into a weight: log2 of how
// much more (or less) than average you act on a source, smoothed toward
// the average for sources with little history, and bounded.
func learnedWeights(engagement map[string]db.SourceEngagement) map[string]float64 {
	var shown, engaged float64
	for _, e := range engagement {
		shown += e.Shown
		engaged += e.Engaged
	}
	out := map[string]float64{}
	if shown == 0 || engaged == 0 {
		return out
	}
	global := engaged / shown
	for src, e := range engagement {
		rate := (e.Engaged + engagementPrior*global) / (e.Shown + engagementPrior)
		w := 0.4 * math.Log2(rate/global)
		out[src] = math.Max(-learnedLimit, math.Min(learnedLimit, w))
	}
	return out
}

// preference is the more/less mark from the Sources page.
func preference(src model.Source) float64 {
	switch src.Config["rank"] {
	case "more":
		return preferenceWeight
	case "less":
		return -preferenceWeight
	}
	return 0
}

// applyTaste sets source weights and topic affinity on a day's candidates.
// dayVecs are the vectors the day is ranked with; embedded says whether
// they are stored embeddings.
func (s *Server) applyTaste(rows []model.ItemRow, cands []rank.Candidate, embedded bool) (map[string]float64, error) {
	learned, items, err := s.taste()
	if err != nil {
		return nil, err
	}
	weights := map[string]float64{}
	for _, row := range rows {
		weights[row.Source.ID] = learned[row.Source.ID] + preference(row.Source)
	}
	if len(items) == 0 {
		return weights, nil
	}
	var dayVecs, tasteVecs [][]float32
	if embedded {
		ids := make([]string, len(items))
		for i, item := range items {
			ids[i] = item.ID
		}
		stored, err := s.Store.Embeddings(s.EmbedModel, ids)
		if err != nil {
			return nil, err
		}
		for _, item := range items {
			if v, ok := stored[item.ID]; ok {
				tasteVecs = append(tasteVecs, v)
			}
		}
		if len(tasteVecs) >= 10 {
			for _, c := range cands {
				dayVecs = append(dayVecs, c.Vec)
			}
		}
	}
	if dayVecs == nil {
		// One TF-IDF space over the day and your taste items together.
		texts := make([]string, 0, len(rows)+len(items))
		for _, row := range rows {
			texts = append(texts, db.EmbedText(row.Item.Title, row.Item.Excerpt, row.Item.PlainText))
		}
		for _, item := range items {
			texts = append(texts, item.Text)
		}
		all := rank.TFIDF(texts)
		dayVecs, tasteVecs = all[:len(rows)], all[len(rows):]
	}
	raw := make([]float64, len(cands))
	for i := range cands {
		raw[i] = rank.Affinity(dayVecs[i], tasteVecs)
	}
	for i, p := range rank.Percentiles(raw) {
		cands[i].Affinity = p
	}
	return weights, nil
}

// learnedSummary lists the sources the feed has learned to lift or lower
// most, for the tuning page.
func (s *Server) learnedSummary() ([]map[string]any, error) {
	learned, _, err := s.taste()
	if err != nil {
		return nil, err
	}
	sources, err := s.Store.ListSources()
	if err != nil {
		return nil, err
	}
	var out []map[string]any
	for _, src := range sources {
		w := learned[src.ID] + preference(src)
		pref, _ := src.Config["rank"].(string)
		if math.Abs(w) < 0.1 && pref == "" {
			continue
		}
		out = append(out, map[string]any{"source": src.Name, "weight": math.Round(w*100) / 100, "preference": pref})
	}
	sort.Slice(out, func(a, b int) bool { return out[a]["weight"].(float64) > out[b]["weight"].(float64) })
	return out, nil
}
