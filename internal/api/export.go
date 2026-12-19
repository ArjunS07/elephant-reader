package api

import (
	"encoding/xml"
	"net/http"
	"sort"
	"strings"
	"time"

	"elephant/internal/model"
)

// exportedSource is the portable part of a source: what you would need to
// recreate it elsewhere, without sync state such as etags or errors.
type exportedSource struct {
	Name            string         `json:"name"`
	SourceType      string         `json:"sourceType"`
	Folder          string         `json:"folder"`
	FeedURL         string         `json:"feedUrl,omitempty"`
	EmailAlias      string         `json:"emailAlias,omitempty"`
	DefaultOpenMode string         `json:"defaultOpenMode"`
	DefaultQueue    string         `json:"defaultQueue"`
	Enabled         bool           `json:"enabled"`
	Config          map[string]any `json:"config,omitempty"`
}

type opmlDoc struct {
	XMLName xml.Name      `xml:"opml"`
	Version string        `xml:"version,attr"`
	Title   string        `xml:"head>title"`
	Created string        `xml:"head>dateCreated"`
	Body    []opmlOutline `xml:"body>outline"`
}

type opmlOutline struct {
	Text       string        `xml:"text,attr"`
	Title      string        `xml:"title,attr,omitempty"`
	Type       string        `xml:"type,attr,omitempty"`
	XMLURL     string        `xml:"xmlUrl,attr,omitempty"`
	Kind       string        `xml:"elephantType,attr,omitempty"`
	EmailAlias string        `xml:"elephantEmail,attr,omitempty"`
	Paused     string        `xml:"elephantPaused,attr,omitempty"`
	Children   []opmlOutline `xml:"outline"`
}

// exportSources downloads every source as OPML (default) or JSON. The OPML
// groups feeds by folder, so importing it back restores the folders.
func (s *Server) exportSources(w http.ResponseWriter, r *http.Request) {
	sources, err := s.Store.ListSources()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	topics, err := s.Store.SourceTopics()
	if err != nil {
		writeStoreError(w, err)
		return
	}
	now := time.Now().UTC()
	stamp := now.Format("2006-01-02")
	switch strings.ToLower(r.URL.Query().Get("format")) {
	case "json":
		out := make([]exportedSource, 0, len(sources))
		for _, src := range sources {
			out = append(out, exportedSource{
				Name: src.Name, SourceType: src.SourceType, Folder: exportFolder(src, topics),
				FeedURL: src.FeedURL, EmailAlias: src.EmailAlias,
				DefaultOpenMode: src.DefaultOpenMode, DefaultQueue: src.DefaultQueue,
				Enabled: src.Enabled, Config: src.Config,
			})
		}
		w.Header().Set("Content-Disposition", `attachment; filename="elephant-sources-`+stamp+`.json"`)
		writeJSON(w, http.StatusOK, map[string]any{"exportedAt": now.Format(time.RFC3339), "sources": out})
	case "", "opml", "xml":
		doc := opmlDoc{Version: "2.0", Title: "Elephant sources", Created: now.Format(time.RFC1123Z), Body: opmlFolders(sources, topics)}
		body, err := xml.MarshalIndent(doc, "", "  ")
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		w.Header().Set("Content-Type", "text/x-opml; charset=utf-8")
		w.Header().Set("Content-Disposition", `attachment; filename="elephant-sources-`+stamp+`.opml"`)
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(xml.Header))
		_, _ = w.Write(body)
		_, _ = w.Write([]byte("\n"))
	default:
		writeError(w, http.StatusBadRequest, "format must be opml or json")
	}
}

// exportFolder is the source's topic folder, else its format.
func exportFolder(src model.Source, topics map[string]string) string {
	if topic := topics[src.ID]; topic != "" {
		return topic
	}
	return src.Folder
}

func opmlFolders(sources []model.Source, topics map[string]string) []opmlOutline {
	groups := map[string][]opmlOutline{}
	for _, src := range sources {
		entry := opmlOutline{Text: src.Name, Title: src.Name, Kind: src.SourceType, EmailAlias: src.EmailAlias}
		if src.FeedURL != "" {
			entry.Type = "rss"
			entry.XMLURL = src.FeedURL
		}
		if !src.Enabled {
			entry.Paused = "true"
		}
		folder := strings.TrimSpace(exportFolder(src, topics))
		if folder == "" {
			folder = "Other"
		}
		groups[folder] = append(groups[folder], entry)
	}
	names := make([]string, 0, len(groups))
	for name := range groups {
		names = append(names, name)
	}
	sort.Strings(names)
	out := make([]opmlOutline, 0, len(names))
	for _, name := range names {
		out = append(out, opmlOutline{Text: name, Title: name, Children: groups[name]})
	}
	return out
}
