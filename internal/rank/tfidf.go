package rank

import (
	"hash/fnv"
	"math"
	"strings"
	"unicode"
)

// tfidfDims is the hashed vocabulary size. Collisions are rare at a few
// hundred short documents and only make unrelated items look slightly alike.
const tfidfDims = 2048

// TFIDF returns a unit vector per text, weighted by inverse document
// frequency across texts. It is the fallback when no embeddings are
// stored: weaker on meaning, but needs nothing outside the process.
func TFIDF(texts []string) [][]float32 {
	docs := make([]map[uint32]float64, len(texts))
	df := map[uint32]int{}
	for i, text := range texts {
		tf := map[uint32]float64{}
		for _, tok := range tokens(text) {
			tf[hashToken(tok)]++
		}
		for h := range tf {
			df[h]++
		}
		docs[i] = tf
	}
	n := float64(len(texts))
	out := make([][]float32, len(texts))
	for i, tf := range docs {
		vec := make([]float32, tfidfDims)
		var norm float64
		for h, count := range tf {
			// Smoothed IDF. A term in every document still counts a little.
			w := (1 + math.Log(count)) * math.Log((1+n)/(1+float64(df[h])))
			vec[h] += float32(w)
			norm += w * w
		}
		if norm == 0 {
			out[i] = nil
			continue
		}
		scale := float32(1 / math.Sqrt(norm))
		for j := range vec {
			vec[j] *= scale
		}
		out[i] = vec
	}
	return out
}

func hashToken(tok string) uint32 {
	h := fnv.New32a()
	_, _ = h.Write([]byte(tok))
	return h.Sum32() % tfidfDims
}

// tokens lowercases, splits on anything that isn't a letter or digit, and
// drops stopwords and one-letter tokens.
func tokens(text string) []string {
	fields := strings.FieldsFunc(strings.ToLower(text), func(r rune) bool {
		return !unicode.IsLetter(r) && !unicode.IsDigit(r)
	})
	out := fields[:0]
	for _, f := range fields {
		if len([]rune(f)) < 2 || stopwords[f] {
			continue
		}
		out = append(out, f)
	}
	return out
}

var stopwords = func() map[string]bool {
	m := map[string]bool{}
	for _, w := range strings.Fields(`a about after all also an and any are as at be been but by can could did do does
for from had has have he her his how i if in into is it its just like may more most my new no not now of on one only or
other our out over she so some such than that the their them then there these they this to up us was we were what when
which who why will with would you your show hn ask via`) {
		m[w] = true
	}
	return m
}()
