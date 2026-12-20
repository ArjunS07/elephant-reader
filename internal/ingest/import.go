package ingest

import (
	"bytes"
	"context"
	"encoding/csv"
	"encoding/xml"
	"io"
	"net/url"
	"path/filepath"
	"strings"

	"elephant/internal/db"
	"elephant/internal/model"
)

type ImportResult struct {
	Added   int `json:"added"`
	Skipped int `json:"skipped"`
	Total   int `json:"total"`
}

type ImportOptions struct {
	Filename string
	Format   string
}

type sourceDraft struct {
	Name            string
	SourceType      string
	Folder          string
	DefaultOpenMode string
	DefaultQueue    string
	FeedURL         string
	Config          map[string]any
}

func ImportBytes(ctx context.Context, store *db.Store, data []byte, opt ImportOptions) (ImportResult, error) {
	format := DetectFormat(opt.Filename, opt.Format, data)
	var drafts []sourceDraft
	var err error
	switch format {
	case "opml":
		drafts, err = ParseOPML(data)
	default:
		drafts, err = ParseYouTubeCSV(data)
	}
	if err != nil {
		return ImportResult{}, err
	}
	existing, err := store.FeedURLs()
	if err != nil {
		return ImportResult{}, err
	}
	seen := map[string]struct{}{}
	for raw := range existing {
		seen[NormalizeFeedURL(raw)] = struct{}{}
	}
	result := ImportResult{}
	for _, draft := range drafts {
		key := NormalizeFeedURL(draft.FeedURL)
		if key == "" || draft.Name == "" {
			continue
		}
		result.Total++
		if _, ok := seen[key]; ok {
			result.Skipped++
			continue
		}
		seen[key] = struct{}{}
		if draft.Config == nil {
			draft.Config = map[string]any{}
		}
		sourceType, label, topic := model.ByFormat(draft.SourceType, draft.Folder)
		source, err := store.InsertSource(model.Source{
			ID:              model.NewID("src_"),
			Name:            draft.Name,
			SourceType:      sourceType,
			Folder:          label,
			DefaultOpenMode: draft.DefaultOpenMode,
			DefaultQueue:    draft.DefaultQueue,
			FeedURL:         strings.TrimSpace(draft.FeedURL),
			Config:          draft.Config,
			Enabled:         true,
		})
		if err != nil {
			return result, err
		}
		if topic != "" {
			if err := store.FileSource(source.ID, topic); err != nil {
				return result, err
			}
		}
		result.Added++
	}
	return result, nil
}

func DetectFormat(name, hint string, data []byte) string {
	switch strings.ToLower(strings.TrimSpace(hint)) {
	case "youtube", "csv":
		return "youtube"
	case "opml", "xml":
		return "opml"
	}
	switch strings.ToLower(filepath.Ext(name)) {
	case ".csv":
		return "youtube"
	case ".opml", ".xml":
		return "opml"
	}
	trimmed := bytes.TrimSpace(data)
	if bytes.HasPrefix(trimmed, []byte("<")) {
		return "opml"
	}
	return "youtube"
}

func ParseYouTubeCSV(data []byte) ([]sourceDraft, error) {
	data = bytes.TrimPrefix(data, []byte("\uFEFF"))
	reader := csv.NewReader(bytes.NewReader(data))
	reader.FieldsPerRecord = -1
	reader.TrimLeadingSpace = true
	rows, err := reader.ReadAll()
	if err != nil {
		return nil, err
	}
	idCol, titleCol := 0, 2
	start := 0
	if len(rows) > 0 && looksLikeHeader(rows[0]) {
		idCol, titleCol = headerIndexes(rows[0])
		start = 1
	}
	var out []sourceDraft
	for _, row := range rows[start:] {
		if len(row) == 0 || strings.TrimSpace(strings.Join(row, "")) == "" {
			continue
		}
		channelID := field(row, idCol)
		title := field(row, titleCol)
		if channelID == "" {
			continue
		}
		if title == "" {
			title = channelID
		}
		out = append(out, sourceDraft{
			Name:            title,
			SourceType:      "youtube",
			Folder:          "Video",
			DefaultOpenMode: "external",
			DefaultQueue:    "feed",
			FeedURL:         "https://www.youtube.com/feeds/videos.xml?channel_id=" + url.QueryEscape(channelID),
			Config:          map[string]any{},
		})
	}
	return out, nil
}

func ParseOPML(data []byte) ([]sourceDraft, error) {
	dec := xml.NewDecoder(bytes.NewReader(data))
	dec.CharsetReader = func(_ string, input io.Reader) (io.Reader, error) { return input, nil }
	var headTitle string
	var inTitle bool
	var podcasts bool
	type frame struct {
		name string
		feed bool
	}
	type outline struct {
		name, xmlURL, parent, kind string
	}
	var stack []frame
	var outlines []outline
	for {
		tok, err := dec.Token()
		if err == io.EOF {
			break
		}
		if err != nil {
			return nil, err
		}
		switch el := tok.(type) {
		case xml.StartElement:
			local := strings.ToLower(el.Name.Local)
			if local == "title" && len(stack) == 0 {
				inTitle = true
			}
			if local != "outline" {
				continue
			}
			text := attr(el, "text")
			if text == "" {
				text = attr(el, "title")
			}
			xmlURL := attr(el, "xmlUrl")
			// Overcast's export marks each show with an overcastId.
			if attr(el, "overcastId") != "" {
				podcasts = true
			}
			parent := ""
			for i := len(stack) - 1; i >= 0; i-- {
				if !stack[i].feed && stack[i].name != "" {
					parent = stack[i].name
					break
				}
			}
			if xmlURL != "" {
				outlines = append(outlines, outline{text, xmlURL, parent, attr(el, "elephantType")})
				stack = append(stack, frame{name: text, feed: true})
			} else {
				stack = append(stack, frame{name: text})
			}
		case xml.EndElement:
			local := strings.ToLower(el.Name.Local)
			if local == "title" {
				inTitle = false
			}
			if local == "outline" && len(stack) > 0 {
				stack = stack[:len(stack)-1]
			}
		case xml.CharData:
			if inTitle {
				headTitle += string(el)
			}
		}
	}
	// An Overcast export is a list of podcasts.
	if strings.Contains(strings.ToLower(headTitle), "overcast") {
		podcasts = true
	}
	var out []sourceDraft
	for _, outline := range outlines {
		feedURL := strings.TrimSpace(outline.xmlURL)
		if feedURL == "" {
			continue
		}
		name := strings.TrimSpace(outline.name)
		if name == "" {
			name = hostOf(feedURL)
		}
		draft := sourceDraft{
			Name:         name,
			FeedURL:      feedURL,
			DefaultQueue: "feed",
			Config:       map[string]any{},
		}
		if podcasts {
			draft.SourceType = "podcast"
			draft.Folder = "Podcasts"
			draft.DefaultOpenMode = "reader"
		} else {
			draft.SourceType = "rss"
			draft.DefaultOpenMode = "reader"
			// Elephant's own exports record each source's type.
			if kind := strings.TrimSpace(outline.kind); kind != "" && kind != "newsletter" && model.ValidSourceType(kind) {
				draft.SourceType = kind
				draft.DefaultOpenMode = defaultOpenMode(kind)
			}
			if strings.TrimSpace(outline.parent) != "" {
				draft.Folder = strings.TrimSpace(outline.parent)
			} else {
				draft.Folder = "RSS"
			}
		}
		out = append(out, draft)
	}
	return out, nil
}

func defaultOpenMode(sourceType string) string {
	switch sourceType {
	case "hn", "youtube", "snapshot":
		return "external"
	}
	return "reader"
}

func NormalizeFeedURL(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	parsed, err := url.Parse(raw)
	if err != nil || parsed.Host == "" {
		return strings.TrimRight(strings.ToLower(raw), "/")
	}
	parsed.Host = strings.ToLower(parsed.Host)
	parsed.Fragment = ""
	if parsed.Path != "/" {
		parsed.Path = strings.TrimRight(parsed.Path, "/")
	}
	return parsed.String()
}

func looksLikeHeader(row []string) bool {
	for _, cell := range row {
		if strings.Contains(strings.ToLower(cell), "channel") {
			return true
		}
	}
	return false
}

func headerIndexes(row []string) (idCol, titleCol int) {
	idCol, titleCol = 0, 2
	for i, cell := range row {
		name := strings.ToLower(strings.TrimSpace(cell))
		switch {
		case strings.Contains(name, "channel id"):
			idCol = i
		case strings.Contains(name, "title"):
			titleCol = i
		}
	}
	return idCol, titleCol
}

func field(row []string, index int) string {
	if index < 0 || index >= len(row) {
		return ""
	}
	return strings.TrimSpace(row[index])
}
