package api

import "net/http"

type tuneItem struct {
	ID          string `json:"id"`
	Title       string `json:"title"`
	Source      string `json:"source"`
	SourceType  string `json:"sourceType"`
	Points      *int   `json:"points,omitempty"`
	PublishedAt string `json:"publishedAt"`
}

type tuneStatus struct {
	Picks  int `json:"picks"`
	Target int `json:"target"`
	// Learned lists sources the feed lifts or lowers from your picks, your
	// Read, Later and Favorites, and your more/less marks, highest first.
	Learned []map[string]any `json:"learned"`
}

func (s *Server) tuneStatus(w http.ResponseWriter, r *http.Request) {
	picks, err := s.Store.PickCount()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	learned, err := s.learnedSummary()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, tuneStatus{Picks: picks, Target: pickTarget, Learned: learned})
}
