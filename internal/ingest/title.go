package ingest

import (
	"strings"
	"unicode"

	"elephant/internal/db"
)

// titleMax bounds a title made from an item's text.
const titleMax = 80

// BareTitle reports whether a title gives a reader nothing to go on, such
// as a YouTube video titled ".": fewer than two letters or digits.
func BareTitle(title string) bool {
	n := 0
	for _, r := range title {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			if n++; n >= 2 {
				return false
			}
		}
	}
	return true
}

// TitleFromText makes a title from an item's own words: its first sentence
// of three or more words, links dropped, cut to titleMax at a word. It
// returns "" when the text has no such sentence.
func TitleFromText(text string) string {
	text = strings.Join(strings.Fields(urlRE.ReplaceAllString(text, " ")), " ")
	for _, sentence := range splitSentences(text) {
		sentence = strings.Trim(sentence, " -–—|:·")
		if len(strings.Fields(sentence)) < 3 {
			continue
		}
		if len([]rune(sentence)) <= titleMax {
			return sentence
		}
		cut := string([]rune(sentence)[:titleMax])
		if i := strings.LastIndex(cut, " "); i > titleMax/2 {
			cut = cut[:i]
		}
		return strings.TrimRight(cut, " ,;:-") + "…"
	}
	return ""
}

// readableTitle keeps a title unless it is bare, then uses the item's text,
// and else keeps the bare title: it is still what the author chose.
func readableTitle(title string, texts ...string) string {
	if !BareTitle(title) {
		return title
	}
	for _, text := range texts {
		if made := TitleFromText(text); made != "" {
			return made
		}
	}
	return title
}

// RepairBareTitles gives items already stored with a bare title one made
// from their text. It returns how many it changed.
func RepairBareTitles(store *db.Store) (int, error) {
	items, err := store.ItemTitles()
	if err != nil {
		return 0, err
	}
	fixed := 0
	for _, item := range items {
		if !BareTitle(item.Title) {
			continue
		}
		excerpt, plain, err := store.ItemText(item.ID)
		if err != nil {
			return fixed, err
		}
		title := readableTitle(item.Title, excerpt, plain)
		if title == item.Title {
			continue
		}
		if err := store.SetTitle(item.ID, title); err != nil {
			return fixed, err
		}
		fixed++
	}
	return fixed, nil
}
