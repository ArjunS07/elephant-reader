package model

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"slices"
	"strings"
)

// NewID is prefix plus 16 random hex characters.
func NewID(prefix string) string {
	buf := make([]byte, 8)
	rand.Read(buf)
	return prefix + hex.EncodeToString(buf)
}

type Source struct {
	ID              string         `json:"id"`
	Name            string         `json:"name"`
	SourceType      string         `json:"sourceType"`
	Folder          string         `json:"folder"`
	DefaultOpenMode string         `json:"defaultOpenMode"`
	DefaultQueue    string         `json:"defaultQueue"`
	FeedURL         string         `json:"feedUrl,omitempty"`
	EmailAlias      string         `json:"emailAlias,omitempty"`
	Config          map[string]any `json:"config,omitempty"`
	Enabled         bool           `json:"enabled"`
	LastFetchedAt   *string        `json:"lastFetchedAt"`
	ETag            string         `json:"etag,omitempty"`
	LastModified    string         `json:"lastModified,omitempty"`
	LastError       string         `json:"lastError,omitempty"`
	LastStatus      string         `json:"lastStatus,omitempty"`
	CreatedAt       string         `json:"createdAt"`
	UpdatedAt       string         `json:"updatedAt"`
}

type QuoteReply struct {
	Text     string `json:"text"`
	URL      string `json:"url,omitempty"`
	Traction string `json:"traction,omitempty"`
}

type DiscussionQuote struct {
	Speaker     string       `json:"speaker"`
	Affiliation string       `json:"affiliation,omitempty"`
	Text        string       `json:"text"`
	URL         string       `json:"url,omitempty"`
	Kind        string       `json:"kind,omitempty"`
	Traction    string       `json:"traction,omitempty"`
	Replies     []QuoteReply `json:"replies,omitempty"`
}

type Item struct {
	ID               string            `json:"id"`
	SourceID         string            `json:"sourceId"`
	ExternalID       string            `json:"externalId"`
	CanonicalURL     string            `json:"canonicalUrl"`
	DiscussionURL    string            `json:"discussionUrl,omitempty"`
	Title            string            `json:"title"`
	Author           string            `json:"author"`
	PublishedAt      string            `json:"publishedAt"`
	PublishedDay     string            `json:"publishedDay"`
	OpenMode         string            `json:"openMode"`
	ActionURL        string            `json:"actionUrl"`
	ContentMarkdown  string            `json:"contentMarkdown,omitempty"`
	PlainText        string            `json:"plainText"`
	Excerpt          string            `json:"excerpt,omitempty"`
	TractionNote     string            `json:"tractionNote,omitempty"`
	DiscussionQuotes []DiscussionQuote `json:"discussionQuotes,omitempty"`
	Metadata         json.RawMessage   `json:"metadata"`
	CreatedAt        string            `json:"createdAt"`
	UpdatedAt        string            `json:"updatedAt"`
}

type UserItemState struct {
	InLater      bool    `json:"inLater"`
	SavedAt      *string `json:"savedAt"`
	ReadAt       *string `json:"readAt"`
	ReadProgress float64 `json:"readProgress"`
	// FavoritedAt is set while the item is a favorite. It is independent of
	// Read and Later.
	FavoritedAt *string `json:"favoritedAt"`
	// TrashedAt is set while the item is in the trash. Trashed items are
	// hidden from the feed, folders, Later, Read, Favorites and search, and
	// stay in the database so a later sync does not bring them back.
	TrashedAt *string `json:"trashedAt"`
}

type Highlight struct {
	ID        string `json:"id"`
	ItemID    string `json:"itemId"`
	Quote     string `json:"quote"`
	Prefix    string `json:"prefix"`
	Suffix    string `json:"suffix"`
	Note      string `json:"note"`
	Color     string `json:"color"`
	CreatedAt string `json:"createdAt"`
	UpdatedAt string `json:"updatedAt"`
}

type Preferences struct {
	Theme       string  `json:"theme"`
	FontFamily  string  `json:"fontFamily"`
	FontSize    float64 `json:"fontSize"`
	LineHeight  float64 `json:"lineHeight"`
	ColumnWidth string  `json:"columnWidth"`
	Align       string  `json:"align"`
	// LetterSpacing is extra tracking in the reader, in em.
	LetterSpacing float64 `json:"letterSpacing"`
	UpdatedAt     string  `json:"updatedAt"`
}

// Folder is a feed. Its items are the ones its rules admitted.
type Folder struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Position  int    `json:"position"`
	IsInbox   bool   `json:"isInbox"`
	CreatedAt string `json:"createdAt"`
	UpdatedAt string `json:"updatedAt"`
}

// FolderRule sends one source (Match "source", Value a source id) or every
// source of a type (Match "type", Value a source type) into a folder. A nil
// CapCount means no cap and 0 excludes. A type rule's cap is shared by the
// whole type, and a source rule overrides its type rule.
type FolderRule struct {
	Match     string `json:"match"`
	Value     string `json:"value"`
	CapCount  *int   `json:"capCount"`
	CapPeriod string `json:"capPeriod,omitempty"`
}

type ItemRow struct {
	Item           Item          `json:"item"`
	Source         Source        `json:"source"`
	State          UserItemState `json:"state"`
	HighlightCount int           `json:"highlightCount"`
}

type Feed struct {
	Day      string         `json:"day"`
	PrevDay  *string        `json:"prevDay"`
	NextDay  *string        `json:"nextDay"`
	Earliest *string        `json:"earliest"`
	Latest   *string        `json:"latest"`
	Counts   map[string]int `json:"counts"`
	Items    []ItemRow      `json:"items"`
}

type InitialState struct {
	InLater *bool   `json:"inLater,omitempty"`
	ReadAt  *string `json:"readAt,omitempty"`
}

type IngestItem struct {
	ID              string `json:"id,omitempty"`
	SourceID        string `json:"sourceId,omitempty"`
	ExternalID      string `json:"externalId,omitempty"`
	CanonicalURL    string `json:"canonicalUrl"`
	DiscussionURL   string `json:"discussionUrl,omitempty"`
	Title           string `json:"title"`
	Author          string `json:"author,omitempty"`
	PublishedAt     string `json:"publishedAt,omitempty"`
	OpenMode        string `json:"openMode,omitempty"`
	ActionURL       string `json:"actionUrl,omitempty"`
	ContentMarkdown string `json:"contentMarkdown,omitempty"`
	// ContentHTML is article HTML to convert into ContentMarkdown on ingest.
	// It replaces ContentMarkdown when both are sent.
	ContentHTML      string            `json:"contentHtml,omitempty"`
	PlainText        string            `json:"plainText,omitempty"`
	Excerpt          string            `json:"excerpt,omitempty"`
	TractionNote     string            `json:"tractionNote,omitempty"`
	DiscussionQuotes []DiscussionQuote `json:"discussionQuotes,omitempty"`
	Metadata         json.RawMessage   `json:"metadata,omitempty"`
	InitialState     *InitialState     `json:"initialState,omitempty"`
}

type IngestResult struct {
	Item    Item `json:"item"`
	Created bool `json:"created"`
}

// SourceTypes lists every source type, in the order the schema CHECK names them.
var SourceTypes = []string{"rss", "newsletter", "youtube", "hn", "papers", "podcast", "snapshot", "manual"}

// FormatLabels names each source type. A source's folder field holds its
// type's label; topics live in folders.
var FormatLabels = map[string]string{
	"rss": "RSS", "newsletter": "Newsletters", "youtube": "Video", "hn": "HN",
	"papers": "Papers", "podcast": "Podcasts", "snapshot": "Briefings", "manual": "Saved",
}

// FormatLabel is the label for a source type, or "" for an unknown type.
func FormatLabel(sourceType string) string {
	return FormatLabels[sourceType]
}

// IsFormatLabel reports whether a folder label names a format rather than a
// topic. "ML Digest", "Blogs" and "Later" are older labels that were never
// topics.
func IsFormatLabel(label string) bool {
	label = strings.TrimSpace(label)
	if label == "" {
		return true
	}
	for _, known := range []string{"ML Digest", "Blogs", "Later"} {
		if strings.EqualFold(known, label) {
			return true
		}
	}
	for _, known := range FormatLabels {
		if strings.EqualFold(known, label) {
			return true
		}
	}
	return false
}

// ByFormat splits a source's type and folder label into its format and its
// topic: ML Digest sources are papers, and a label that is not a format is a
// topic, returned for a folder to hold. The label returned names the format.
func ByFormat(sourceType, folder string) (string, string, string) {
	folder = strings.TrimSpace(folder)
	if strings.EqualFold(folder, "ML Digest") {
		sourceType = "papers"
	}
	topic := ""
	if !IsFormatLabel(folder) {
		topic = folder
	}
	return sourceType, FormatLabel(sourceType), topic
}

func ValidSourceType(v string) bool {
	return slices.Contains(SourceTypes, v)
}

func ValidOpenMode(v string) bool {
	switch v {
	case "reader", "external":
		return true
	default:
		return false
	}
}

func ValidQueue(v string) bool {
	return v == "feed" || v == "later"
}

// ValidTheme accepts the three themes and "auto", which follows the device's
// light or dark appearance.
func ValidTheme(v string) bool {
	return v == "light" || v == "warm" || v == "dark" || v == "auto"
}

func ValidFont(v string) bool {
	switch v {
	case "inter", "lora", "newsreader", "bitter", "charter", "atkinson":
		return true
	default:
		return false
	}
}

func ValidWidth(v string) bool {
	return v == "cozy" || v == "standard" || v == "wide"
}

func ValidAlign(v string) bool {
	return v == "left" || v == "center"
}
