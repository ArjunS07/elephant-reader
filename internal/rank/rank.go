// Package rank orders a day of feed items so topics and sources are spread
// out instead of arriving in long runs. It is a greedy maximal marginal
// relevance (MMR) re-ranker: every slot takes the item with the best base
// score after penalties for looking like, or sharing a source with, the
// items just placed. A pacing term keeps each source near its share of the
// day, so a source with few items isn't used up at the top and the rest of
// the day left to the busiest one. Nothing is dropped; only the order changes.
package rank

import (
	"encoding/json"
	"math"
	"sort"
	"time"
)

// Candidate is one item to place.
type Candidate struct {
	ID          string
	SourceID    string
	PublishedAt time.Time
	// Quality is a 0..1 signal inside the item's source, such as an HN
	// points percentile. Negative means none, which counts as 0.5.
	Quality float64
	// Vec is a unit-length topic vector. Nil means the item has none and
	// only the source penalty applies to it.
	Vec []float32
	// HN marks Hacker News items, whose share Knobs.HNShare scales.
	HN bool
	// Affinity is 0..1: how close the item is to what you've read, saved
	// and favourited, as a percentile within the day.
	Affinity float64
}

// Params are the knobs the tuning session fits. Zero values are not
// meaningful; start from Defaults.
type Params struct {
	Recency float64 // β: weight of newness within the day
	Quality float64 // γ: weight of Candidate.Quality
	Topic   float64 // λ: penalty per unit of cosine similarity to a recent item
	Source  float64 // μ: penalty for recent items from the same source, halving with each step back
	Pace    float64 // ρ: pull toward each source's share of the day so far
	Window  int     // W: how many placed items the penalties look back over
	// SourceWeight adds a per-source preference to the base score.
	SourceWeight map[string]float64
	// ShareScale scales a source's target share of the slots (default 1).
	// Below 1 the source gets fewer of the top slots and its remaining
	// items sink toward the end; nothing is dropped.
	ShareScale map[string]float64
	// Taste weighs Candidate.Affinity. Every exploreEvery-th slot ignores
	// it, so topics you haven't engaged with still get seen.
	Taste float64
}

// exploreEvery leaves one slot in this many to items regardless of taste.
const exploreEvery = 10

// Defaults are hand-set starting values, used until tuning replaces them.
func Defaults() Params {
	return Params{Recency: 1.0, Quality: 0.6, Topic: 1.2, Source: 0.8, Pace: 1.5, Window: 6}
}

// Order returns the candidates' indexes in feed order.
func Order(items []Candidate, p Params) []int {
	return orderWith(items, p, similarities(items))
}

// orderWith is Order with the similarity matrix already computed, so a
// search over settings computes it once per day.
func orderWith(items []Candidate, p Params, sims [][]float64) []int {
	n := len(items)
	if n == 0 {
		return []int{}
	}
	if p.Window < 1 {
		p.Window = 1
	}
	base := baseScores(items, p)
	share := map[string]float64{}
	var total float64
	for _, item := range items {
		w := 1.0
		if scale, ok := p.ShareScale[item.SourceID]; ok {
			w = scale
		}
		share[item.SourceID] += w
		total += w
	}
	for src := range share {
		if total > 0 {
			share[src] /= total
		}
	}
	placedBy := map[string]int{}
	placed := make([]int, 0, n)
	used := make([]bool, n)
	for len(placed) < n {
		best, bestScore := -1, math.Inf(-1)
		start := len(placed) - p.Window
		if start < 0 {
			start = 0
		}
		recent := placed[start:]
		for i := range items {
			if used[i] {
				continue
			}
			score := base[i]
			maxSim, same := 0.0, 0.0
			for k := len(recent) - 1; k >= 0; k-- {
				j := recent[k]
				if items[j].SourceID == items[i].SourceID {
					// The item just placed counts 1, the one before 1/2, and so on.
					same += math.Pow(0.5, float64(len(recent)-1-k))
				}
				if sim := sims[i][j]; sim > maxSim {
					maxSim = sim
				}
			}
			src := items[i].SourceID
			// How far behind its share of the slots so far this source is.
			behind := share[src]*float64(len(placed)+1) - float64(placedBy[src])
			score += p.Pace*behind - p.Topic*maxSim - p.Source*same
			if (len(placed)+1)%exploreEvery == 0 {
				score -= p.Taste * items[i].Affinity
			}
			// Ties keep newest first, so equal scores read like the old feed.
			if score > bestScore || (score == bestScore && newer(items[i], items[best])) {
				best, bestScore = i, score
			}
		}
		used[best] = true
		placedBy[items[best].SourceID]++
		placed = append(placed, best)
	}
	return placed
}

// baseScores combines recency, quality and source weight. Recency is the
// item's rank by publish time within the set, from 1 (newest) to 0
// (oldest), so a day's spread of times doesn't change its weight.
func baseScores(items []Candidate, p Params) []float64 {
	n := len(items)
	byTime := make([]int, n)
	for i := range byTime {
		byTime[i] = i
	}
	sort.SliceStable(byTime, func(a, b int) bool { return newer(items[byTime[a]], items[byTime[b]]) })
	recency := make([]float64, n)
	for rank, i := range byTime {
		if n > 1 {
			recency[i] = 1 - float64(rank)/float64(n-1)
		} else {
			recency[i] = 1
		}
	}
	out := make([]float64, n)
	for i, item := range items {
		q := item.Quality
		if q < 0 {
			q = 0.5
		}
		out[i] = p.Recency*recency[i] + p.Quality*q + p.SourceWeight[item.SourceID] + p.Taste*item.Affinity
	}
	return out
}

func newer(a, b Candidate) bool {
	if !a.PublishedAt.Equal(b.PublishedAt) {
		return a.PublishedAt.After(b.PublishedAt)
	}
	return a.ID > b.ID
}

// similarities is the pairwise cosine matrix, computed once so the greedy
// loop only looks values up.
func similarities(items []Candidate) [][]float64 {
	n := len(items)
	out := make([][]float64, n)
	for i := range out {
		out[i] = make([]float64, n)
	}
	for i := 0; i < n; i++ {
		for j := i + 1; j < n; j++ {
			sim := cosine(items[i].Vec, items[j].Vec)
			out[i][j], out[j][i] = sim, sim
		}
	}
	return out
}

// cosine assumes unit vectors, so it is a dot product. Mismatched or
// missing vectors are unrelated.
func cosine(a, b []float32) float64 {
	if len(a) == 0 || len(a) != len(b) {
		return 0
	}
	var dot float64
	for i := range a {
		dot += float64(a[i]) * float64(b[i])
	}
	return dot
}

// Percentiles maps each value to its 0..1 rank among values. Equal values
// share a rank. A single value gets 1.
func Percentiles(values []float64) []float64 {
	n := len(values)
	out := make([]float64, n)
	if n == 1 {
		out[0] = 1
		return out
	}
	for i, v := range values {
		below := 0
		for _, w := range values {
			if w < v {
				below++
			}
		}
		out[i] = float64(below) / float64(n-1)
	}
	return out
}

// HNQuality is each HN item's points percentile among the HN items, and
// fallback for every other item and for HN items without readable points.
func HNQuality(sourceTypes []string, metadata [][]byte, fallback float64) []float64 {
	out := make([]float64, len(sourceTypes))
	var idx []int
	var points []float64
	for i, sourceType := range sourceTypes {
		out[i] = fallback
		if sourceType != "hn" {
			continue
		}
		var meta struct {
			Points float64 `json:"points"`
		}
		if json.Unmarshal(metadata[i], &meta) == nil {
			idx = append(idx, i)
			points = append(points, meta.Points)
		}
	}
	for k, p := range Percentiles(points) {
		out[idx[k]] = p
	}
	return out
}

// Affinity is how close v is to a set of taste vectors: the mean of its
// three highest cosines, which one stray match can't dominate.
func Affinity(v []float32, taste [][]float32) float64 {
	if len(v) == 0 || len(taste) == 0 {
		return 0
	}
	top := [3]float64{-1, -1, -1}
	for _, t := range taste {
		c := cosine(v, t)
		if c > top[2] {
			top[2] = c
			sort.Sort(sort.Reverse(sort.Float64Slice(top[:])))
		}
	}
	sum, n := 0.0, 0
	for _, c := range top {
		if c > -1 {
			sum += c
			n++
		}
	}
	return sum / float64(n)
}
