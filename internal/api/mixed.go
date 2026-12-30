package api

import (
	"encoding/json"
	"time"

	"elephant/internal/db"
	"elephant/internal/model"
	"elephant/internal/rank"
)

// mixed reorders a day's items so topics and sources are spread out. It
// uses stored embeddings when every item has one, and TF-IDF over the same
// text otherwise, so all items share one vector space.
func (s *Server) mixed(items []model.ItemRow) ([]model.ItemRow, error) {
	if len(items) < 3 {
		return items, nil
	}
	cands, err := s.candidates(items)
	if err != nil {
		return nil, err
	}
	knobs, err := s.knobs()
	if err != nil {
		return nil, err
	}
	out := make([]model.ItemRow, 0, len(items))
	for _, i := range rank.Order(cands, knobs.Params(cands)) {
		out = append(out, items[i])
	}
	return out, nil
}

// candidates turns a day's rows into ranker input. Vectors are stored
// embeddings when every item has one, and TF-IDF over the same text
// otherwise, so all items share one vector space.
func (s *Server) candidates(items []model.ItemRow) ([]rank.Candidate, error) {
	ids := make([]string, len(items))
	for i, row := range items {
		ids[i] = row.Item.ID
	}
	var vecs map[string][]float32
	if s.EmbedModel != "" {
		stored, err := s.Store.Embeddings(s.EmbedModel, ids)
		if err != nil {
			return nil, err
		}
		if len(stored) == len(items) {
			vecs = stored
		}
	}
	if vecs == nil {
		texts := make([]string, len(items))
		for i, row := range items {
			texts[i] = db.EmbedText(row.Item.Title, row.Item.Excerpt, row.Item.PlainText)
		}
		tfidf := rank.TFIDF(texts)
		vecs = make(map[string][]float32, len(items))
		for i, id := range ids {
			vecs[id] = tfidf[i]
		}
	}
	quality := hnQuality(items)
	cands := make([]rank.Candidate, len(items))
	for i, row := range items {
		published, _ := time.Parse(time.RFC3339, row.Item.PublishedAt)
		cands[i] = rank.Candidate{
			ID:          row.Item.ID,
			SourceID:    row.Source.ID,
			PublishedAt: published,
			Quality:     quality[i],
			Vec:         vecs[row.Item.ID],
			HN:          row.Source.SourceType == "hn",
		}
	}
	return cands, nil
}

// knobs are the fitted ranker settings from the tuning page, or the
// hand-set defaults before any fit.
func (s *Server) knobs() (rank.Knobs, error) {
	settings, err := s.Store.RankerSettings()
	if err != nil || settings == nil {
		return rank.DefaultKnobs(), err
	}
	k := rank.DefaultKnobs()
	if err := json.Unmarshal(settings.Knobs, &k); err != nil {
		return rank.DefaultKnobs(), nil
	}
	return k.Clamp(), nil
}

// hnQuality is each HN item's points percentile among the day's HN items,
// and -1 (no signal) for everything else.
func hnQuality(items []model.ItemRow) []float64 {
	types := make([]string, len(items))
	metadata := make([][]byte, len(items))
	for i, row := range items {
		types[i], metadata[i] = row.Source.SourceType, row.Item.Metadata
	}
	return rank.HNQuality(types, metadata, -1)
}
