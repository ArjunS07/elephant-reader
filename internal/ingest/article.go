package ingest

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime"
	"net/http"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"elephant/internal/content"
	"elephant/internal/model"

	"golang.org/x/net/html/charset"
)

const (
	// The reader's wait for a linked page. A site slower than this opens on the web.
	articleTimeout  = 12 * time.Second
	maxArticleBytes = 5 << 20
	// Less text than this is a landing page or a paywall, not an article.
	// The same floor as the share extension and the Chrome extension.
	minArticleChars = 280
	// Sites that turn away unknown clients serve a browser.
	articleUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
)

var errNotArticle = errors.New("no readable article")

// NeedsArticle reports whether item is a link that opens in the reader
// before its article has been fetched: a Hacker News story.
func NeedsArticle(item model.Item) bool {
	return item.OpenMode == "reader" &&
		strings.TrimSpace(item.ContentMarkdown) == "" &&
		itemKind(item.Metadata) == "hn" &&
		item.CanonicalURL != item.DiscussionURL
}

// FillArticle fetches item's page and stores its article, so the link
// reads like any other article from then on. A page it can't read
// (a PDF, a paywall, a video) makes the item open on the web instead.
// Two opens of the same item at once share one fetch.
func (s *Service) FillArticle(ctx context.Context, item model.Item) error {
	s.articleMu.Lock()
	if s.articles == nil {
		s.articles = map[string]chan struct{}{}
	}
	if wait, ok := s.articles[item.ID]; ok {
		s.articleMu.Unlock()
		select {
		case <-wait:
			return nil
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	done := make(chan struct{})
	s.articles[item.ID] = done
	s.articleMu.Unlock()
	defer func() {
		s.articleMu.Lock()
		delete(s.articles, item.ID)
		s.articleMu.Unlock()
		close(done)
	}()

	// Not the request's context: a reader that gives up waiting should
	// still find the article next time.
	fetchCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), articleTimeout)
	defer cancel()
	article, err := s.fetchArticle(fetchCtx, item.CanonicalURL)
	if err != nil {
		if errors.Is(err, errNotArticle) || fetchCtx.Err() == nil {
			return errors.Join(err, s.Store.SetOpenMode(item.ID, "external"))
		}
		// A timeout may be the network, not the page: try again next open.
		return err
	}
	excerpt := Excerpt(article.Text, article.Markdown, item.Metadata, "", item.Title)
	return s.Store.FillArticle(item.ID, article.Markdown, article.Text, excerpt)
}

func (s *Service) fetchArticle(ctx context.Context, pageURL string) (content.Article, error) {
	if err := validateFetchScheme(pageURL); err != nil {
		return content.Article{}, err
	}
	release, err := s.gate().acquire(ctx, requestHost(pageURL))
	if err != nil {
		return content.Article{}, err
	}
	defer release()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, pageURL, nil)
	if err != nil {
		return content.Article{}, err
	}
	req.Header.Set("User-Agent", articleUserAgent)
	req.Header.Set("Accept", "text/html,application/xhtml+xml;q=0.9,*/*;q=0.5")
	client := s.HTTP
	if client == nil {
		client = SafeClient()
	}
	res, err := client.Do(req)
	if err != nil {
		return content.Article{}, err
	}
	defer res.Body.Close()
	if res.StatusCode < 200 || res.StatusCode >= 300 {
		return content.Article{}, fmt.Errorf("%w: %s", errNotArticle, res.Status)
	}
	contentType := res.Header.Get("Content-Type")
	if media, _, _ := mime.ParseMediaType(contentType); media != "" && media != "text/html" && media != "application/xhtml+xml" {
		return content.Article{}, fmt.Errorf("%w: %s", errNotArticle, media)
	}
	body, err := charset.NewReader(io.LimitReader(res.Body, maxArticleBytes), contentType)
	if err != nil {
		return content.Article{}, err
	}
	page, err := io.ReadAll(body)
	if err != nil {
		return content.Article{}, err
	}
	article, err := content.FromPage(string(page), res.Request.URL.String())
	if err != nil {
		return content.Article{}, fmt.Errorf("%w: %v", errNotArticle, err)
	}
	if utf8.RuneCountInString(strings.TrimSpace(article.Text)) < minArticleChars {
		return content.Article{}, errNotArticle
	}
	return article, nil
}

// articleState is the Service's record of fetches in flight.
type articleState struct {
	articleMu sync.Mutex
	articles  map[string]chan struct{}
}

func itemKind(raw []byte) string {
	var meta struct {
		Kind string `json:"kind"`
	}
	_ = json.Unmarshal(raw, &meta)
	return meta.Kind
}
