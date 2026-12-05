package db

import (
	"net/url"
	"regexp"
	"sort"
	"strings"
)

// URLKey reduces a link to the form two sources would agree on, so the same
// article saved from Instapaper, the extension, an RSS feed and Hacker News
// becomes one item. It ignores the scheme, a leading www., fragments,
// trailing slashes and tracking parameters, and knows the usual YouTube and
// arXiv spellings. It returns "" for links too generic to identify an
// article, such as a bare home page, and for non-web links.
func URLKey(raw string) string {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil {
		return ""
	}
	if scheme := strings.ToLower(u.Scheme); scheme != "http" && scheme != "https" {
		return ""
	}
	host := strings.TrimPrefix(strings.ToLower(u.Hostname()), "www.")
	if host == "" {
		return ""
	}
	path := strings.TrimRight(u.EscapedPath(), "/")
	query := u.Query()

	switch host {
	case "youtu.be":
		if id := strings.Trim(path, "/"); id != "" {
			return "youtube.com/watch?v=" + id
		}
	case "youtube.com", "m.youtube.com", "music.youtube.com":
		if path == "/watch" && query.Get("v") != "" {
			return "youtube.com/watch?v=" + query.Get("v")
		}
	case "arxiv.org", "export.arxiv.org":
		if m := arxivPath.FindStringSubmatch(path); m != nil {
			return "arxiv.org/abs/" + m[1]
		}
	}

	for name := range query {
		if trackingParam(name, path) {
			query.Del(name)
		}
	}
	if path == "" && len(query) == 0 {
		return ""
	}
	key := host + path
	if len(query) > 0 {
		names := make([]string, 0, len(query))
		for name := range query {
			names = append(names, name)
		}
		sort.Strings(names)
		parts := make([]string, 0, len(names))
		for _, name := range names {
			values := query[name]
			sort.Strings(values)
			for _, value := range values {
				parts = append(parts, url.QueryEscape(name)+"="+url.QueryEscape(value))
			}
		}
		key += "?" + strings.Join(parts, "&")
	}
	return key
}

// arxivPath matches /abs/ID, /pdf/ID and /pdf/ID.pdf, with or without a
// version, for new-style IDs and old ones like hep-th/9901001.
var arxivPath = regexp.MustCompile(`^/(?:abs|pdf|html)/([a-z.-]+/\d{7}|\d{4}\.\d{4,5})(?:v\d+)?(?:\.pdf)?$`)

var trackingParams = map[string]bool{
	"fbclid": true, "gclid": true, "dclid": true, "gbraid": true, "wbraid": true, "msclkid": true,
	"mc_cid": true, "mc_eid": true, "igshid": true, "si": true, "ref": true, "ref_src": true, "ref_url": true,
	"_hsenc": true, "_hsmi": true, "mkt_tok": true,
	// Substack share and email links.
	"publication_id": true, "post_id": true, "isfreemail": true, "triedredirect": true, "triggershare": true, "showwelcomeonshare": true,
}

func trackingParam(name, path string) bool {
	lower := strings.ToLower(name)
	if strings.HasPrefix(lower, "utm_") {
		return true
	}
	// Substack posts live at /p/<slug>; there r= is the sharer's referral code.
	if lower == "r" && strings.HasPrefix(path, "/p/") {
		return true
	}
	return trackingParams[lower]
}
