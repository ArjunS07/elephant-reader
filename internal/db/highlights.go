package db

import (
	"slices"
	"strings"
	"unicode"

	"elephant/internal/model"
)

// HighlightGroups lists highlighted articles, the most recently highlighted
// first, each with its highlights in reading order. Trashed articles are left
// out. match is an FTS query (MatchQuery) over title, author, quotes and notes;
// terms are its words, which narrow a group to the highlights whose quote or
// note holds all of them (a group matched only by its title keeps them all).
// color, if set, keeps only highlights of that color. limit and offset page
// through groups, not highlights.
func (s *Store) HighlightGroups(match string, terms []string, color string, limit, offset int) ([]model.HighlightGroup, error) {
	limit, offset = clampPage(limit, offset)
	query := `
SELECT h.item_id, MAX(h.created_at) AS last
FROM highlights h
LEFT JOIN user_item_state st ON st.item_id = h.item_id
WHERE st.trashed_at IS NULL`
	var args []any
	if color != "" {
		query += ` AND h.color = ?`
		args = append(args, color)
	}
	if match != "" {
		query += ` AND h.item_id IN (SELECT item_id FROM items_fts WHERE items_fts MATCH ?)`
		args = append(args, "{title author highlights_text} : ("+match+")")
	}
	query += ` GROUP BY h.item_id ORDER BY last DESC, h.item_id DESC LIMIT ? OFFSET ?`
	args = append(args, limit, offset)
	rows, err := s.SQL.Query(query, args...)
	if err != nil {
		return nil, err
	}
	var ids []string
	last := map[string]string{}
	for rows.Next() {
		var id, at string
		if err := rows.Scan(&id, &at); err != nil {
			rows.Close()
			return nil, err
		}
		ids = append(ids, id)
		last[id] = at
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return nil, err
	}
	out := []model.HighlightGroup{}
	if len(ids) == 0 {
		return out, nil
	}
	in := strings.TrimSuffix(strings.Repeat("?,", len(ids)), ",")
	idArgs := make([]any, len(ids))
	for i, id := range ids {
		idArgs[i] = id
	}

	itemRows, err := s.SQL.Query(listSelect+` WHERE i.id IN (`+in+`)`, idArgs...)
	if err != nil {
		return nil, err
	}
	listed, err := collectRows(itemRows)
	if err != nil {
		return nil, err
	}
	byID := make(map[string]model.ItemRow, len(listed))
	for _, row := range listed {
		byID[row.Item.ID] = row
	}

	texts := map[string]string{}
	textRows, err := s.SQL.Query(`SELECT id, plain_text FROM items WHERE id IN (`+in+`)`, idArgs...)
	if err != nil {
		return nil, err
	}
	for textRows.Next() {
		var id, text string
		if err := textRows.Scan(&id, &text); err != nil {
			textRows.Close()
			return nil, err
		}
		texts[id] = squash(text)
	}
	textRows.Close()
	if err := textRows.Err(); err != nil {
		return nil, err
	}

	hq := `SELECT id, item_id, quote, prefix, suffix, note, color, created_at, updated_at FROM highlights WHERE item_id IN (` + in + `)`
	hargs := idArgs
	if color != "" {
		hq += ` AND color = ?`
		hargs = append(append([]any{}, idArgs...), color)
	}
	hq += ` ORDER BY created_at, id`
	hrows, err := s.SQL.Query(hq, hargs...)
	if err != nil {
		return nil, err
	}
	byItem := map[string][]model.Highlight{}
	for hrows.Next() {
		var h model.Highlight
		if err := hrows.Scan(&h.ID, &h.ItemID, &h.Quote, &h.Prefix, &h.Suffix, &h.Note, &h.Color, &h.CreatedAt, &h.UpdatedAt); err != nil {
			hrows.Close()
			return nil, err
		}
		byItem[h.ItemID] = append(byItem[h.ItemID], h)
	}
	hrows.Close()
	if err := hrows.Err(); err != nil {
		return nil, err
	}

	for _, id := range ids {
		row, ok := byID[id]
		if !ok {
			continue
		}
		highlights := narrow(byItem[id], terms)
		if len(highlights) == 0 {
			continue
		}
		sortReadingOrder(highlights, texts[id])
		out = append(out, model.HighlightGroup{ItemRow: row, Highlights: highlights, HighlightedAt: last[id]})
	}
	return out, nil
}

// narrow keeps the highlights whose quote or note holds every term. If none
// does, the article matched on its title or author, so all of them stay.
func narrow(highlights []model.Highlight, terms []string) []model.Highlight {
	if len(terms) == 0 {
		return highlights
	}
	var kept []model.Highlight
	for _, h := range highlights {
		text := strings.ToLower(h.Quote + "\n" + h.Note)
		all := true
		for _, term := range terms {
			if !strings.Contains(text, strings.ToLower(term)) {
				all = false
				break
			}
		}
		if all {
			kept = append(kept, h)
		}
	}
	if len(kept) == 0 {
		return highlights
	}
	return kept
}

// sortReadingOrder orders highlights by where their quote first appears in
// the article's text. A quote that can't be found (the article changed)
// goes last, in the order it was made.
func sortReadingOrder(highlights []model.Highlight, text string) {
	pos := make(map[string]int, len(highlights))
	for _, h := range highlights {
		at := -1
		if quote := squash(h.Quote); quote != "" {
			if prefixed := strings.Index(text, squash(h.Prefix+h.Quote)); prefixed >= 0 && h.Prefix != "" {
				at = prefixed + len(squash(h.Prefix))
			} else {
				at = strings.Index(text, quote)
			}
		}
		if at < 0 {
			at = len(text) + 1
		}
		pos[h.ID] = at
	}
	// Stable, so equal positions keep creation order.
	slices.SortStableFunc(highlights, func(a, b model.Highlight) int { return pos[a.ID] - pos[b.ID] })
}

// squash collapses runs of whitespace to one space, so a quote taken from
// rendered text still finds itself in the stored plain text.
func squash(s string) string {
	return strings.Join(strings.FieldsFunc(s, unicode.IsSpace), " ")
}
