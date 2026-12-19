package api

import (
	"errors"
	"net/http"
	"time"

	"elephant/internal/db"
	"elephant/internal/model"
)

func (s *Server) listFolders(w http.ResponseWriter, _ *http.Request) {
	folders, err := s.Store.ListFolders()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"folders": folders})
}

func (s *Server) createFolder(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Name string `json:"name"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	folder, err := s.Store.CreateFolder(body.Name)
	if err != nil {
		writeFolderError(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, folder)
}

func (s *Server) patchFolder(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Name     *string `json:"name"`
		Position *int    `json:"position"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	folder, err := s.Store.PatchFolder(r.PathValue("id"), body.Name, body.Position)
	if err != nil {
		writeFolderError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, folder)
}

func (s *Server) deleteFolder(w http.ResponseWriter, r *http.Request) {
	if err := s.Store.DeleteFolder(r.PathValue("id")); err != nil {
		writeFolderError(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) folderRules(w http.ResponseWriter, r *http.Request) {
	rules, err := s.Store.FolderRules(r.PathValue("id"))
	if err != nil {
		writeFolderError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"rules": rules})
}

type rulesBody struct {
	Rules []model.FolderRule `json:"rules"`
}

func (s *Server) putFolderRules(w http.ResponseWriter, r *http.Request) {
	var body rulesBody
	if !decodeJSON(w, r, &body) {
		return
	}
	id := r.PathValue("id")
	if err := s.Store.SetFolderRules(id, body.Rules, time.Now()); err != nil {
		writeFolderError(w, err)
		return
	}
	s.folderRules(w, r)
}

// previewFolder shows what a folder would have held over the last 14 days
// under the rules in the body, without saving them.
func (s *Server) previewFolder(w http.ResponseWriter, r *http.Request) {
	if ok, err := s.Store.FolderExists(r.PathValue("id")); err != nil || !ok {
		writeFolderError(w, errors.Join(err, db.ErrNotFound))
		return
	}
	var body rulesBody
	if !decodeJSON(w, r, &body) {
		return
	}
	preview, err := s.Store.PreviewRules(body.Rules, 14, time.Now())
	if err != nil {
		writeFolderError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, preview)
}

// folderSeen pins the items a folder displayed, so a cap never takes them back.
func (s *Server) folderSeen(w http.ResponseWriter, r *http.Request) {
	var body struct {
		IDs []string `json:"ids"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	if len(body.IDs) > 500 {
		writeError(w, http.StatusBadRequest, "at most 500 ids")
		return
	}
	if err := s.Store.PinSeen(r.PathValue("id"), body.IDs); err != nil {
		writeFolderError(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func writeFolderError(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, db.ErrNotFound):
		writeError(w, http.StatusNotFound, "not found")
	case errors.Is(err, db.ErrInboxFixed):
		writeError(w, http.StatusConflict, err.Error())
	case errors.Is(err, db.ErrFolderName), errors.Is(err, db.ErrInvalidRule):
		writeError(w, http.StatusBadRequest, err.Error())
	default:
		writeError(w, http.StatusInternalServerError, err.Error())
	}
}
