package ingest

import (
	"encoding/json"
	"regexp"
	"strings"
)

var (
	mdLinkRE    = regexp.MustCompile(`\[([^\]]+)\]\([^)]*\)`)
	codeRE      = regexp.MustCompile("(?s)```[\\s\\S]*?```")
	inlineRE    = regexp.MustCompile("`([^`]+)`")
	urlRE       = regexp.MustCompile(`https?://\S+`)
	privacyRE   = regexp.MustCompile(`(?i)\bsee\s+\S+\s+for\s+privacy(?:\s+and\s+opt-out)?\s+information\.?`)
	imageRE     = regexp.MustCompile(`!\[[^\]]*]\([^)]*\)`)
	mdHeadRE    = regexp.MustCompile(`(?m)^#{1,6}\s+`)
	mdQuoteRE   = regexp.MustCompile(`(?m)^>\s?`)
	mdListRE    = regexp.MustCompile(`(?m)^(?:[-*+]|\d+[.)])\s+`)
	strongRE    = regexp.MustCompile(`\*\*([^*\n]+)\*\*`)
	emRE        = regexp.MustCompile(`\*([^*\n]+)\*`)
	underlineRE = regexp.MustCompile(`(^|\W)_{1,2}([^_\n]+?)_{1,2}(\W|$)`)
	strikeRE    = regexp.MustCompile(`~~([^~\n]+)~~`)
	escapeRE    = regexp.MustCompile("\\\\([\\\\`*_{}\\[\\]()#+\\-.!|~>])")
	escapedRE   = regexp.MustCompile(`[\x{E000}-\x{E07F}]`)
)

// Backslash-escaped characters are held as private-use runes while the
// markdown is stripped, so an escaped \* is not taken for emphasis.
func protectEscapes(text string) string {
	return escapeRE.ReplaceAllStringFunc(text, func(m string) string { return string(rune(0xE000 + int(m[1]))) })
}

func restoreEscapes(text string) string {
	return escapedRE.ReplaceAllStringFunc(text, func(m string) string { return string(rune([]rune(m)[0] - 0xE000)) })
}

func PlainFromMarkdown(source string) string {
	text := codeRE.ReplaceAllString(source, " ")
	text = protectEscapes(text)
	text = inlineRE.ReplaceAllString(text, "$1")
	text = imageRE.ReplaceAllString(text, " ")
	text = mdLinkRE.ReplaceAllString(text, "$1")
	text = mdHeadRE.ReplaceAllString(text, "")
	text = mdQuoteRE.ReplaceAllString(text, "")
	text = mdListRE.ReplaceAllString(text, "")
	// Strip emphasis markers, not every * and _: snake_case and 2*3 stay intact.
	text = strongRE.ReplaceAllString(text, "$1")
	text = emRE.ReplaceAllString(text, "$1")
	text = underlineRE.ReplaceAllString(text, "$1$2$3")
	text = strikeRE.ReplaceAllString(text, "$1")
	text = restoreEscapes(text)
	return strings.Join(strings.Fields(text), " ")
}

func Excerpt(plain, markdown string, metadata json.RawMessage, provided, title string) string {
	if strings.TrimSpace(provided) != "" {
		return finishExcerpt(cleanBoilerplate(provided), title)
	}
	text := strings.TrimSpace(plain)
	if text == "" {
		var meta struct {
			Kind     string `json:"kind"`
			Abstract string `json:"abstract"`
		}
		_ = json.Unmarshal(metadata, &meta)
		if meta.Kind == "paper" && strings.TrimSpace(meta.Abstract) != "" {
			text = meta.Abstract
		} else {
			text = PlainFromMarkdown(markdown)
		}
	}
	text = cleanBoilerplate(text)
	if text == "" {
		return ""
	}
	sentences := splitSentences(text)
	var chosen []string
	count := 0
	limit := 2
	if len(sentences) < limit {
		limit = len(sentences)
	}
	for _, sentence := range sentences[:limit] {
		parts := strings.Fields(sentence)
		if len(chosen) == 0 && len(parts) > 35 {
			return strings.Join(parts[:32], " ")
		}
		if len(chosen) > 0 && count+len(parts) > 35 {
			break
		}
		chosen = append(chosen, sentence)
		count += len(parts)
		if count >= 25 {
			break
		}
	}
	return finishExcerpt(strings.TrimSpace(strings.Join(chosen, " ")), title)
}

func finishExcerpt(text, title string) string {
	text = strings.TrimSpace(text)
	if text == "" || sameText(text, title) {
		return ""
	}
	return text
}

func sameText(a, b string) bool {
	norm := func(s string) string {
		s = strings.ToLower(strings.Join(strings.Fields(s), " "))
		return strings.TrimRight(s, ".!?")
	}
	left, right := norm(a), norm(b)
	return left != "" && left == right
}

func cleanBoilerplate(text string) string {
	text = privacyRE.ReplaceAllString(text, " ")
	lines := strings.Split(text, "\n")
	end := len(lines)
	for end > 0 && promoLine(lines[end-1]) {
		end--
	}
	text = strings.Join(lines[:end], "\n")
	sentences := splitSentences(text)
	cut := len(sentences)
	for cut > 0 && promoSentence(sentences[cut-1]) {
		cut--
	}
	return strings.Join(strings.Fields(strings.Join(sentences[:cut], " ")), " ")
}

func promoLine(line string) bool {
	line = strings.TrimSpace(line)
	if line == "" {
		return true
	}
	// A paragraph that ends with a sponsor URL still has prose in front of it.
	// Leave that line intact so sentence trimming can drop only the trailer.
	if strings.Contains(line, ". ") {
		without := strings.TrimSpace(urlRE.ReplaceAllString(line, " "))
		if len(strings.Fields(without)) > 2 {
			return false
		}
	}
	return promoSentence(line)
}

func promoSentence(sentence string) bool {
	sentence = strings.TrimSpace(sentence)
	if sentence == "" {
		return true
	}
	lower := strings.ToLower(sentence)
	if strings.Contains(lower, "utm_") ||
		strings.Contains(lower, "omnystudio.com/listener") ||
		strings.Contains(lower, "megaphone.fm/adchoices") ||
		strings.Contains(lower, "for privacy") {
		return true
	}
	if strings.Contains(lower, "://") {
		without := strings.Join(strings.Fields(urlRE.ReplaceAllString(sentence, " ")), " ")
		if len(strings.Fields(without)) <= 6 {
			return true
		}
	}
	return false
}

func splitSentences(text string) []string {
	var out []string
	start := 0
	for i, r := range text {
		if r != '.' && r != '!' && r != '?' {
			continue
		}
		next := i + len(string(r))
		if next < len(text) && text[next] != ' ' {
			continue
		}
		sentence := strings.TrimSpace(text[start:next])
		if sentence != "" {
			out = append(out, sentence)
		}
		start = next
	}
	if tail := strings.TrimSpace(text[start:]); tail != "" {
		out = append(out, tail)
	}
	if len(out) == 0 {
		return []string{text}
	}
	return out
}
