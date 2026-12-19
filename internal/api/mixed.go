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
		}
	}
	params := rank.Defaults()
	params.ShareScale = map[string]float64{}
	for _, row := range items {
		// HN posts far more than anything else and is read least, so it gets
		// a smaller share of the top. Its best stories still rise by points.
		if row.Source.SourceType == "hn" {
			params.ShareScale[row.Source.ID] = hnShareScale
		}
	}
	out := make([]model.ItemRow, 0, len(items))
	for _, i := range rank.Order(cands, params) {
		out = append(out, items[i])
	}
	return out, nil
}

// hnShareScale shrinks HN's target share of the slots. At 0.4, a day that
// is half HN shows HN in about a quarter of the top slots, and the rest of
// its stories toward the end.
const hnShareScale = 0.4

// hnQuality is each HN item's points percentile among the day's HN items,
// and -1 (no signal) for everything else.
func hnQuality(items []model.ItemRow) []float64 {
	out := make([]float64, len(items))
	var idx []int
	var points []float64
	for i, row := range items {
		out[i] = -1
		if row.Source.SourceType != "hn" {
			continue
		}
		var meta struct {
			Points float64 `json:"points"`
		}
		if json.Unmarshal(row.Item.Metadata, &meta) == nil {
			idx = append(idx, i)
			points = append(points, meta.Points)
		}
	}
	for k, p := range rank.Percentiles(points) {
		out[idx[k]] = p
	}
	return out
}
