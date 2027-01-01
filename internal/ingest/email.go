package ingest

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/mail"
	"strconv"
	"strings"
	"time"

	"elephant/internal/content"
	"elephant/internal/db"
	"elephant/internal/model"
)

// Email is one received message: its headers as sent, and its bodies.
type Email struct {
	From      string
	Subject   string
	MessageID string
	Date      string
	HTML      string
	Text      string
}

var (
	ErrNoSender     = errors.New("the email has no sender")
	ErrSourcePaused = errors.New("the source is paused")
)

// InboundEmail files a message under the newsletter source for its sender.
// All newsletters share one inbox address, so the sender is what tells them
// apart, and the first email from a new one creates its source.
func (s *Service) InboundEmail(email Email) (model.IngestResult, error) {
	sender, err := parseSender(email.From)
	if err != nil {
		return model.IngestResult{}, err
	}
	source, err := s.senderSource(sender)
	if err != nil {
		return model.IngestResult{}, err
	}
	if !source.Enabled {
		return model.IngestResult{}, ErrSourcePaused
	}
	markdown := strings.TrimSpace(email.Text)
	plain := PlainFromMarkdown(markdown)
	if strings.TrimSpace(email.HTML) != "" {
		if article, err := content.FromEmail(email.HTML); err == nil && article.Markdown != "" {
			markdown = article.Markdown
			plain = article.Text
		}
	}
	subject := strings.TrimSpace(email.Subject)
	if subject == "" {
		subject = "(no subject)"
	}
	if plain == "" {
		plain = subject
	}
	// The mail service may deliver a message twice; its Message-ID is the same.
	key := strings.TrimSpace(email.MessageID)
	if key == "" {
		key = subject + "\n" + email.Date
	}
	sum := sha256.Sum256([]byte(sender.Address + "\n" + key))
	id := hex.EncodeToString(sum[:8])
	return s.ingestOne(model.IngestItem{
		SourceID:     source.ID,
		ExternalID:   "email-" + id,
		CanonicalURL: "https://newsletter.local/" + source.ID + "/" + id,
		Title:        subject,
		Author:       sender.Name,
		PublishedAt:  sentAt(email.Date, time.Now()).UTC().Format(time.RFC3339),
		OpenMode:     source.DefaultOpenMode,
		// The email's web copy, when it links one, is what "Open original"
		// opens. Without one the item keeps its placeholder URL, which the
		// apps hide.
		ActionURL:       content.BrowserLink(email.HTML),
		ContentMarkdown: markdown,
		PlainText:       plain,
		Metadata:        json.RawMessage(`{"kind":"generic"}`),
	})
}

// parseSender reads a From header. The address is lowercased, and the name
// falls back to the address when the header has none.
func parseSender(from string) (mail.Address, error) {
	parsed, err := mail.ParseAddress(from)
	if err != nil {
		// Display names with unquoted punctuation are common and not valid.
		open, end := strings.LastIndex(from, "<"), strings.LastIndex(from, ">")
		if open < 0 || end < open {
			return mail.Address{}, ErrNoSender
		}
		if parsed, err = mail.ParseAddress(from[open : end+1]); err != nil {
			return mail.Address{}, ErrNoSender
		}
		parsed.Name = strings.Trim(from[:open], ` "'`)
	}
	sender := mail.Address{Name: strings.TrimSpace(parsed.Name), Address: strings.ToLower(parsed.Address)}
	if sender.Name == "" {
		sender.Name = sender.Address
	}
	return sender, nil
}

// sentAt is the Date header, or now when it is missing, unreadable, or ahead
// of the clock, which would pin the letter to the top of the feed.
func sentAt(date string, now time.Time) time.Time {
	sent, err := mail.ParseDate(date)
	if err != nil || sent.After(now) {
		return now
	}
	return sent
}

// senderSource finds the source for a sender: the one that already takes its
// mail, else a newsletter added by hand under the same name that has neither a
// feed nor a sender yet, else a new one.
func (s *Service) senderSource(sender mail.Address) (model.Source, error) {
	source, err := s.Store.FindSourceByAlias(sender.Address)
	if !errors.Is(err, db.ErrNotFound) {
		return source, err
	}
	sources, err := s.Store.ListSources()
	if err != nil {
		return model.Source{}, err
	}
	for _, source := range sources {
		if source.SourceType == "newsletter" && source.FeedURL == "" && source.EmailAlias == "" && strings.EqualFold(source.Name, sender.Name) {
			return s.Store.PatchSource(source.ID, db.SourcePatch{EmailAlias: &sender.Address})
		}
	}
	sourceType, folder := model.ByFormat("newsletter", "")
	source, err = s.Store.InsertSource(model.Source{
		ID:              s.NewSourceID(sender.Name),
		Name:            sender.Name,
		SourceType:      sourceType,
		Folder:          folder,
		DefaultOpenMode: "reader",
		DefaultQueue:    "feed",
		EmailAlias:      sender.Address,
		Enabled:         true,
	})
	if err != nil {
		// Another email from the same sender may have created it just now.
		if existing, findErr := s.Store.FindSourceByAlias(sender.Address); findErr == nil {
			return existing, nil
		}
	}
	return source, err
}

// NewSourceID derives an id from the name, adding a number when a source
// already has it ("src_hn", "src_hn2", ...).
func (s *Service) NewSourceID(name string) string {
	base := "src_" + strings.ReplaceAll(Slug(name), "-", "")
	if base == "src_" {
		base = "src_manual"
	}
	id := base
	for n := 2; ; n++ {
		if _, err := s.Store.GetSource(id); errors.Is(err, db.ErrNotFound) {
			return id
		}
		id = base + strconv.Itoa(n)
	}
}
