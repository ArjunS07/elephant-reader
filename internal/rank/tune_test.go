package rank

import (
	"fmt"
	"math/rand"
	"testing"
	"time"
)

func TestPerturbStaysInRangeAndDiffers(t *testing.T) {
	rng := rand.New(rand.NewSource(1))
	for i := 0; i < 200; i++ {
		a, b, changed := Perturb(rng, DefaultKnobs())
		if a == b || len(changed) == 0 || len(changed) > 2 {
			t.Fatalf("pair %d: %+v %+v %v", i, a, b, changed)
		}
		if a.Clamp() != a || b.Clamp() != b {
			t.Fatalf("out of range: %+v %+v", a, b)
		}
	}
}

// A simulated reader who dislikes HN at the top: the fit should give the
// hnShare feature a negative weight, and the search should lower HNShare.
func TestFitAndSearchLearnAPreference(t *testing.T) {
	rng := rand.New(rand.NewSource(2))
	var days [][]Candidate
	for d := 0; d < 4; d++ {
		var items []Candidate
		for i := 0; i < 30; i++ {
			items = append(items, Candidate{ID: fmt.Sprint(d, "hn", i), SourceID: "hn", HN: true, PublishedAt: day.Add(time.Duration(rng.Intn(1440)) * time.Minute), Quality: rng.Float64()})
		}
		for i := 0; i < 20; i++ {
			items = append(items, Candidate{ID: fmt.Sprint(d, "o", i), SourceID: fmt.Sprint("src", i%7), PublishedAt: day.Add(time.Duration(rng.Intn(1440)) * time.Minute), Quality: -1})
		}
		days = append(days, items)
	}
	start := DefaultKnobs()
	start.HNShare = 0.8
	var choices []Choice
	for i := 0; i < 40; i++ {
		items := days[i%len(days)]
		// Like the tuning page, retry until the two tops differ.
		var fa, fb []float64
		for try := 0; try < 8; try++ {
			a, b, _ := Perturb(rng, start)
			fa, fb = Features(items, Order(items, a.Params(items))), Features(items, Order(items, b.Params(items)))
			if fa[0] != fb[0] {
				break
			}
		}
		outcome := 0.5
		if fa[0] < fb[0] {
			outcome = 1
		} else if fa[0] > fb[0] {
			outcome = 0
		}
		choices = append(choices, Choice{A: fa, B: fb, Outcome: outcome})
	}
	w := FitWeights(choices)
	if w[0] >= 0 {
		t.Fatalf("hnShare weight %.2f, want negative (weights %v)", w[0], w)
	}
	var ds []Day
	for _, items := range days {
		ds = append(ds, Day{Items: items})
	}
	best, _ := Search(rng, ds, w, start, 60)
	if best.HNShare >= start.HNShare {
		t.Fatalf("search kept HNShare at %.2f", best.HNShare)
	}
}

func TestFeaturesShape(t *testing.T) {
	items := []Candidate{
		{ID: "a", SourceID: "hn", HN: true, PublishedAt: at(3), Quality: 1},
		{ID: "b", SourceID: "hn", HN: true, PublishedAt: at(2), Quality: 0},
		{ID: "c", SourceID: "blog", PublishedAt: at(1), Quality: -1},
	}
	f := Features(items, []int{0, 1, 2})
	want := []float64{2.0 / 3, 2.0 / 3, 2.0 / 3, 0, 0.5, 0.5}
	for i := range want {
		if d := f[i] - want[i]; d > 1e-9 || d < -1e-9 {
			t.Fatalf("features %v, want %v", f, want)
		}
	}
}

func TestSearchMovesEachKnobAtMostAStep(t *testing.T) {
	rng := rand.New(rand.NewSource(4))
	var items []Candidate
	for i := 0; i < 30; i++ {
		items = append(items, Candidate{ID: fmt.Sprint(i), SourceID: fmt.Sprint("s", i%3), HN: i%3 == 0, PublishedAt: at(i % 24), Quality: rng.Float64()})
	}
	// Huge weights would push every knob to an edge without the bound.
	w := []float64{-50, -50, 50, -50, 50, 50}
	center := DefaultKnobs()
	best, _ := Search(rng, []Day{{Items: items}}, w, center, 80)
	for _, spec := range knobSpecs {
		moved := *spec.get(&best) - *spec.get(&center)
		if limit := fitStep*(spec.max-spec.min) + 1e-9; moved > limit || moved < -limit {
			t.Fatalf("%s moved %.2f, limit %.2f", spec.name, moved, limit)
		}
	}
}
