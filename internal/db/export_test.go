package db

import "elephant/internal/model"

// UpdateItem rewrites an item through the same upsert as ingest.
func (s *Store) UpdateItem(id string, item ItemWrite, initial *model.InitialState) (model.Item, error) {
	item.ID = id
	return s.InsertItem(item, initial)
}
