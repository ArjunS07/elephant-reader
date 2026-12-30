package rank

import (
	"math"
	"math/rand"
	"sort"
)

// Knobs are the ranker settings the tuning page fits from A/B choices.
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

// DefaultKnobs are the hand-set values used until a fit replaces them.
func DefaultKnobs() Knobs {
	d := Defaults()
	return Knobs{Recency: d.Recency, Quality: d.Quality, Topic: d.Topic, Source: d.Source, Pace: d.Pace, HNShare: 0.4}
}

type knobSpec struct {
	name     string
	min, max float64
	get      func(*Knobs) *float64
}

var knobSpecs = []knobSpec{
	{"recency", 0, 2, func(k *Knobs) *float64 { return &k.Recency }},
	{"quality", 0, 1.5, func(k *Knobs) *float64 { return &k.Quality }},
	{"topic", 0, 2.5, func(k *Knobs) *float64 { return &k.Topic }},
	{"source", 0, 1.6, func(k *Knobs) *float64 { return &k.Source }},
	{"pace", 0, 3, func(k *Knobs) *float64 { return &k.Pace }},
	{"hnShare", 0.1, 1, func(k *Knobs) *float64 { return &k.HNShare }},
}

// Clamp keeps every knob inside its range.
func (k Knobs) Clamp() Knobs {
	for _, spec := range knobSpecs {
		v := spec.get(&k)
		*v = math.Min(spec.max, math.Max(spec.min, *v))
	}
	return k
}

// Day is one day's candidates with the per-source weights and taste
// weight that apply to it, which tuning doesn't change.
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

// Perturb returns two settings around center that differ in one or two
// knobs, pushed to opposite sides by about a third of each knob's range.
// A pair that differs in little teaches the most per choice.
func Perturb(rng *rand.Rand, center Knobs) (a, b Knobs, changed []string) {
	a, b = center.Clamp(), center.Clamp()
	n := 1 + rng.Intn(2)
	for _, i := range rng.Perm(len(knobSpecs))[:n] {
		spec := knobSpecs[i]
		delta := (spec.max - spec.min) / 3
		c := *spec.get(&a)
		lo, hi := math.Max(spec.min, c-delta/2), math.Min(spec.max, c+delta/2)
		// Near an edge, keep the full spread by pushing the other side.
		if hi-lo < delta {
			if lo == spec.min {
				hi = math.Min(spec.max, lo+delta)
			} else {
				lo = math.Max(spec.min, hi-delta)
			}
		}
		*spec.get(&a), *spec.get(&b) = lo, hi
		changed = append(changed, spec.name)
	}
	if rng.Intn(2) == 0 {
		a, b = b, a
	}
	return a, b, changed
}

// SlateSize is how many items of each ordering the tuning page shows.
const SlateSize = 12

// FeatureNames name the entries of Features, in order.
var FeatureNames = []string{"hnShare", "longestRun", "distinctTop6", "adjacentSimilarity", "recency", "hnQuality"}

// Features describe the top of an ordering: what the tuning page asks you
// to judge. Each is in 0..1.
func Features(items []Candidate, order []int) []float64 {
	top := order[:min(SlateSize, len(order))]
	if len(top) == 0 {
		return make([]float64, len(FeatureNames))
	}
	n := float64(len(top))
	// Recency rank across the whole day: 1 newest, 0 oldest.
	byTime := make([]int, len(items))
	for i := range byTime {
		byTime[i] = i
	}
	sort.SliceStable(byTime, func(x, y int) bool { return newer(items[byTime[x]], items[byTime[y]]) })
	recency := make([]float64, len(items))
	for r, i := range byTime {
		if len(items) > 1 {
			recency[i] = 1 - float64(r)/float64(len(items)-1)
		}
	}
	var hn, rec, qual, sim float64
	var hnCount int
	run, longest := 0, 0
	for k, i := range top {
		rec += recency[i]
		if items[i].HN {
			hn++
			hnCount++
			q := items[i].Quality
			if q < 0 {
				q = 0.5
			}
			qual += q
		}
		if k > 0 && items[i].SourceID == items[top[k-1]].SourceID {
			run++
		} else {
			run = 1
		}
		longest = max(longest, run)
		if k > 0 {
			sim += cosine(items[i].Vec, items[top[k-1]].Vec)
		}
	}
	distinct := map[string]bool{}
	for _, i := range top[:min(6, len(top))] {
		distinct[items[i].SourceID] = true
	}
	hnQ := 0.5
	if hnCount > 0 {
		hnQ = qual / float64(hnCount)
	}
	adj := 0.0
	if len(top) > 1 {
		adj = sim / (n - 1)
	}
	return []float64{hn / n, float64(longest) / n, float64(len(distinct)) / float64(min(6, len(top))), adj, rec / n, hnQ}
}

// Choice is one answer from the tuning page: the features of both slates
// and how A fared (1 won, 0 lost, 0.5 no preference).
type Choice struct {
	A, B    []float64
	Outcome float64
}

// FitWeights fits a Bradley-Terry model, P(A beats B) = σ(w·(A−B)), by
// gradient descent with an L2 penalty that keeps weights small when the
// answers are few or noisy. Positive weight: you prefer more of that feature.
func FitWeights(choices []Choice) []float64 {
	w := make([]float64, len(FeatureNames))
	if len(choices) == 0 {
		return w
	}
	const (
		steps = 2000
		rate  = 0.5
		l2    = 0.05
	)
	for range steps {
		grad := make([]float64, len(w))
		for _, c := range choices {
			z := 0.0
			for j := range w {
				z += w[j] * (c.A[j] - c.B[j])
			}
			p := 1 / (1 + math.Exp(-z))
			for j := range w {
				grad[j] += (c.Outcome - p) * (c.A[j] - c.B[j])
			}
		}
		for j := range w {
			w[j] += rate * (grad[j]/float64(len(choices)) - l2*w[j])
		}
	}
	return w
}

// Utility scores an ordering's features under fitted weights.
func Utility(w, features []float64) float64 {
	u := 0.0
	for j := range w {
		u += w[j] * features[j]
	}
	return u
}

// fitStep bounds how far one fit may move each knob from where it was, as
// a share of the knob's range. A linear preference model always prefers an
// extreme, so without a bound a few noisy answers would slam knobs to
// their limits; with it, each round of answers moves the feed a step.
const fitStep = 0.25

// Search tries tries random knob settings near center (plus center itself)
// on the given days and returns the one whose orderings the fitted weights
// like best on average. No knob moves more than fitStep of its range.
func Search(rng *rand.Rand, days []Day, w []float64, center Knobs, tries int) (Knobs, float64) {
	sims := make([][][]float64, len(days))
	for d, day := range days {
		sims[d] = similarities(day.Items)
	}
	score := func(k Knobs) float64 {
		total := 0.0
		for d, day := range days {
			total += Utility(w, Features(day.Items, orderWith(day.Items, k.ParamsFor(day), sims[d])))
		}
		return total / float64(max(1, len(days)))
	}
	center = center.Clamp()
	bound := func(k Knobs) Knobs {
		for _, spec := range knobSpecs {
			v, c := spec.get(&k), *spec.get(&center)
			step := fitStep * (spec.max - spec.min)
			*v = math.Min(c+step, math.Max(c-step, *v))
		}
		return k.Clamp()
	}
	best, bestScore := center, score(center)
	for t := 0; t < tries; t++ {
		k := best
		// Mostly local steps from the best so far, sometimes a fresh draw.
		for _, spec := range knobSpecs {
			v := spec.get(&k)
			if t%5 == 4 {
				*v = spec.min + rng.Float64()*(spec.max-spec.min)
			} else {
				*v += rng.NormFloat64() * (spec.max - spec.min) / 8
			}
		}
		k = bound(k)
		if s := score(k); s > bestScore {
			best, bestScore = k, s
		}
	}
	return best, bestScore
}
