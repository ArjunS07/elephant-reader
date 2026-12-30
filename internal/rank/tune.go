package rank

// Knobs are the Mixed ranker's hand-set weights.
type Knobs struct {
	Recency float64 `json:"recency"`
	Quality float64 `json:"quality"`
	Topic   float64 `json:"topic"`
	Source  float64 `json:"source"`
	Pace    float64 `json:"pace"`
	// HNShare scales Hacker News's target share of the slots (1 = its
	// natural share; lower sinks it).
	HNShare float64 `json:"hnShare"`
}

// DefaultKnobs are the values the Mixed feed uses.
func DefaultKnobs() Knobs {
	d := Defaults()
	return Knobs{Recency: d.Recency, Quality: d.Quality, Topic: d.Topic, Source: d.Source, Pace: d.Pace, HNShare: 0.4}
}

// Day is one day's candidates with the per-source weights and taste
// weight learned for it.
type Day struct {
	Items        []Candidate
	SourceWeight map[string]float64
	Taste        float64
}

// ParamsFor is Params plus the day's source weights and taste weight.
func (k Knobs) ParamsFor(d Day) Params {
	p := k.Params(d.Items)
	p.SourceWeight, p.Taste = d.SourceWeight, d.Taste
	return p
}

// Params turns knobs into ranker params for a set of candidates.
func (k Knobs) Params(items []Candidate) Params {
	p := Defaults()
	p.Recency, p.Quality, p.Topic, p.Source, p.Pace = k.Recency, k.Quality, k.Topic, k.Source, k.Pace
	p.ShareScale = map[string]float64{}
	for _, item := range items {
		if item.HN {
			p.ShareScale[item.SourceID] = k.HNShare
		}
	}
	return p
}
