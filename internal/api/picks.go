package api

import (
	"encoding/json"
	"io"
	"math/rand"
	"net/http"
	"strings"
	"time"

	"elephant/internal/db"
	"elephant/internal/model"
)

const (
	// pickDays bounds how far back one-on-one picks draw items from.
	pickDays = 21
	// pickTarget is how many picks the page suggests.
	pickTarget = 40
	// pickPrior and pickLimit shape a source's weight from picks:
	// pickLimit·(wins−losses)/(wins+losses+pickPrior).
	pickPrior = 3.0
	pickLimit = 0.5
)

type pickItem struct {
	tuneItem
	Excerpt string `json:"excerpt,omitempty"`
}

// tuneItemPair serves two unread items from different sources. Sources you
// have picked between least come up most, so each pick tells the feed
// something it doesn't know yet.
func (s *Server) tuneItemPair(w http.ResponseWriter, r *http.Request) {
	cands, err := s.Store.PickCandidates(time.Now().Add(-pickDays * 24 * time.Hour))
	if err != nil {
		writeStoreError(w, err)
		return
	}
	bySource := map[string][]string{}
	for _, c := range cands {
		bySource[c.SourceID] = append(bySource[c.SourceID], c.ID)
	}
	if len(bySource) < 2 {
		writeError(w, http.StatusConflict, "not enough unread items from different sources")
		return
	}
	picks, err := s.Store.PicksBySource(time.Now())
	if err != nil {
		writeStoreError(w, err)
		return
	}
	rng := rand.New(rand.NewSource(time.Now().UnixNano()))
	first := drawSource(rng, bySource, picks, "")
	second := drawSource(rng, bySource, picks, first)
	var out [2]pickItem
	for i, src := range []string{first, second} {
		ids := bySource[src]
		item, source, _, _, err := s.Store.GetItem(ids[rng.Intn(len(ids))])
		if err != nil {
			writeStoreError(w, err)
			return
		}
		out[i] = toPickItem(item, source)
	}
	count, err := s.Store.PickCount()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"a": out[0], "b": out[1], "count": count, "target": pickTarget})
}

// drawSource picks a source other than skip, weighted toward sources with
// few picks so far.
func drawSource(rng *rand.Rand, bySource map[string][]string, picks map[string]db.SourcePicks, skip string) string {
	total := 0.0
	weights := map[string]float64{}
	for src := range bySource {
		if src == skip {
			continue
		}
		p := picks[src]
		weights[src] = 1 / (1 + p.Wins + p.Losses)
		total += weights[src]
	}
	x := rng.Float64() * total
	last := ""
	for src, w := range weights {
		last = src
		if x -= w; x < 0 {
			return src
		}
	}
	return last
}

func toPickItem(item model.Item, source model.Source) pickItem {
	out := pickItem{tuneItem: tuneItem{ID: item.ID, Title: item.Title, Source: source.Name, SourceType: source.SourceType, PublishedAt: item.PublishedAt}}
	excerpt := strings.Join(strings.Fields(item.Excerpt), " ")
	if len([]rune(excerpt)) > 240 {
		excerpt = string([]rune(excerpt)[:240]) + "…"
	}
	out.Excerpt = excerpt
	if source.SourceType == "hn" {
		var meta struct {
			Points *int `json:"points"`
		}
		if json.Unmarshal(item.Metadata, &meta) == nil {
			out.Points = meta.Points
		}
	}
	return out
}

func (s *Server) tunePick(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Winner string `json:"winner"`
		Loser  string `json:"loser"`
		MS     int    `json:"ms"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<16)).Decode(&body); err != nil || body.Winner == "" || body.Loser == "" || body.Winner == body.Loser {
		writeError(w, http.StatusBadRequest, "winner and loser must be two item ids")
		return
	}
	for _, id := range []string{body.Winner, body.Loser} {
		if _, _, _, _, err := s.Store.GetItem(id); err != nil {
			writeStoreError(w, err)
			return
		}
	}
	count, err := s.Store.AddPick(body.Winner, body.Loser, body.MS)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	s.forgetTaste()
	writeJSON(w, http.StatusOK, map[string]any{"count": count, "target": pickTarget})
}
