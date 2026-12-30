package rank

import (
	"fmt"
	"math"
	"testing"
	"time"
)

var day = time.Date(2026, 12, 17, 0, 0, 0, 0, time.UTC)

func at(hour int) time.Time { return day.Add(time.Duration(hour) * time.Hour) }

func longestRun(items []Candidate, order []int) int {
	best, run := 0, 0
	for k, i := range order {
		if k > 0 && items[i].SourceID == items[order[k-1]].SourceID {
			run++
		} else {
			run = 1
		}
		best = max(best, run)
	}
	return best
}

func isPermutation(t *testing.T, order []int, n int) {
	t.Helper()
	if len(order) != n {
		t.Fatalf("order has %d entries, want %d", len(order), n)
	}
	seen := make([]bool, n)
	for _, i := range order {
		if seen[i] {
			t.Fatalf("index %d placed twice", i)
		}
		seen[i] = true
	}
}

func TestOrderBreaksUpLongRuns(t *testing.T) {
	// Ten HN stories, all newer than four items from other sources: newest
	// first would show all ten in a row.
	var items []Candidate
	for i := 0; i < 10; i++ {
		items = append(items, Candidate{ID: fmt.Sprintf("hn%d", i), SourceID: "hn", PublishedAt: at(20 + i%4), Quality: -1})
	}
	for i, src := range []string{"mr", "papers", "yt", "pod"} {
		items = append(items, Candidate{ID: src, SourceID: src, PublishedAt: at(8 + i), Quality: -1})
	}
	order := Order(items, Defaults())
	isPermutation(t, order, len(items))
	if run := longestRun(items, order); run > 3 {
		t.Fatalf("longest same-source run %d, want at most 3", run)
	}
	// Newest first would put the other four in the last four slots.
	early := map[string]bool{}
	for _, i := range order[:len(items)-2] {
		early[items[i].SourceID] = true
	}
	for _, src := range []string{"mr", "papers", "yt", "pod"} {
		if !early[src] {
			t.Fatalf("%s still at the bottom: %v", src, order)
		}
	}
}

func TestOrderSeparatesSimilarTopics(t *testing.T) {
	texts := []string{
		"Rust compiler borrow checker gets faster incremental builds",
		"Rust compiler borrow checker rewrite lands in nightly builds",
		"Inflation expectations and the Federal Reserve rate path",
		"Robot manipulation policies learned from human video",
	}
	vecs := TFIDF(texts)
	items := make([]Candidate, len(texts))
	for i := range texts {
		// Distinct sources, newest first in input order, so only topic
		// similarity can move the second Rust item.
		items[i] = Candidate{ID: fmt.Sprint(i), SourceID: fmt.Sprint("s", i), PublishedAt: at(23 - i), Quality: -1, Vec: vecs[i]}
	}
	order := Order(items, Defaults())
	isPermutation(t, order, len(items))
	for k := 1; k < len(order); k++ {
		if (order[k] == 0 && order[k-1] == 1) || (order[k] == 1 && order[k-1] == 0) {
			t.Fatalf("the two Rust items are adjacent: %v", order)
		}
	}
}

func TestOrderPrefersQualityWithinSource(t *testing.T) {
	// Among a day of HN stories, a high-points one an hour older still
	// beats a low-points one: an hour is a small step in a full day.
	items := []Candidate{
		{ID: "low", SourceID: "hn", PublishedAt: at(12), Quality: 0},
		{ID: "high", SourceID: "hn", PublishedAt: at(11), Quality: 1},
	}
	for h := 0; h < 10; h++ {
		items = append(items, Candidate{ID: fmt.Sprint("old", h), SourceID: "hn", PublishedAt: at(h), Quality: 0.5})
	}
	order := Order(items, Defaults())
	if items[order[0]].ID != "high" {
		t.Fatalf("high-points story should lead, got %v", order)
	}
}

func TestOrderEdgeCases(t *testing.T) {
	if got := Order(nil, Defaults()); len(got) != 0 {
		t.Fatalf("empty: %v", got)
	}
	one := []Candidate{{ID: "a", SourceID: "s", PublishedAt: at(1), Quality: -1}}
	if got := Order(one, Defaults()); len(got) != 1 || got[0] != 0 {
		t.Fatalf("single: %v", got)
	}
}

func TestTFIDFSimilarity(t *testing.T) {
	vecs := TFIDF([]string{
		"diffusion models for robot planning",
		"robot planning with diffusion models",
		"housing prices in San Francisco",
		"",
	})
	same, diff := cosine(vecs[0], vecs[1]), cosine(vecs[0], vecs[2])
	if same <= diff || same < 0.5 {
		t.Fatalf("similar %.2f, different %.2f", same, diff)
	}
	if vecs[3] != nil {
		t.Fatal("empty text should have no vector")
	}
}

func TestPercentiles(t *testing.T) {
	got := Percentiles([]float64{50, 300, 120, 300})
	want := []float64{0, 2.0 / 3, 1.0 / 3, 2.0 / 3}
	for i := range want {
		if d := got[i] - want[i]; d > 1e-9 || d < -1e-9 {
			t.Fatalf("got %v, want %v", got, want)
		}
	}
	if p := Percentiles([]float64{7}); p[0] != 1 {
		t.Fatalf("single %v", p)
	}
}

func TestShareScaleSinksASource(t *testing.T) {
	var items []Candidate
	for i := 0; i < 20; i++ {
		items = append(items, Candidate{ID: fmt.Sprint("hn", i), SourceID: "hn", PublishedAt: at(23).Add(-time.Duration(i) * time.Minute), Quality: -1})
		items = append(items, Candidate{ID: fmt.Sprint("o", i), SourceID: fmt.Sprint("other", i%5), PublishedAt: at(22).Add(-time.Duration(i) * time.Minute), Quality: -1})
	}
	countTop := func(p Params) int {
		n := 0
		for _, i := range Order(items, p)[:10] {
			if items[i].SourceID == "hn" {
				n++
			}
		}
		return n
	}
	even := countTop(Defaults())
	p := Defaults()
	p.ShareScale = map[string]float64{"hn": 0.4}
	scaled := countTop(p)
	order := Order(items, p)
	isPermutation(t, order, len(items))
	if scaled >= even || scaled > 3 {
		t.Fatalf("HN in the top 10: %d scaled vs %d unscaled", scaled, even)
	}
}

func TestTasteLiftsAffinityButLeavesExploreSlots(t *testing.T) {
	var items []Candidate
	for i := 0; i < 20; i++ {
		items = append(items, Candidate{ID: fmt.Sprint(i), SourceID: fmt.Sprint("s", i), PublishedAt: at(23 - i)})
	}
	items[19].Affinity = 1 // the oldest item matches your taste
	p := DefaultKnobs().Params(items)
	p.Taste = 2
	order := Order(items, p)
	isPermutation(t, order, len(items))
	if order[0] != 19 {
		t.Fatalf("liked item at %v", order)
	}
	// Every 10th slot ignores taste: give every item the same affinity but
	// one and the outlier with none takes slot 10 when it is newest.
	for i := range items {
		items[i].Affinity = 1
	}
	items[0].Affinity = 0
	order = Order(items, p)
	if order[0] == 0 || order[exploreEvery-1] != 0 {
		t.Fatalf("explore slot %v", order)
	}
}

func TestAffinityAveragesTopMatches(t *testing.T) {
	v := []float32{1, 0}
	if got := Affinity(v, [][]float32{{1, 0}, {0, 1}, {0, 1}, {0, 1}}); math.Abs(got-1.0/3) > 1e-6 {
		t.Fatalf("affinity %v", got)
	}
	if Affinity(v, nil) != 0 {
		t.Fatal("empty taste")
	}
}
