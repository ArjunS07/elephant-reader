package ingest

import (
	"testing"
	"time"
)

func TestParseSender(t *testing.T) {
	for from, want := range map[string][2]string{
		`"Axios AI+" <AI.Plus@axios.com>`:           {"Axios AI+", "ai.plus@axios.com"},
		`=?UTF-8?Q?We=E2=80=99re_Here?= <w@b.com>`:  {"We’re Here", "w@b.com"},
		`Tim B. Lee, Understanding AI <tim@ai.org>`: {"Tim B. Lee, Understanding AI", "tim@ai.org"},
		`plain@example.com`:                         {"plain@example.com", "plain@example.com"},
	} {
		got, err := parseSender(from)
		if err != nil || got.Name != want[0] || got.Address != want[1] {
			t.Errorf("%s: %+v %v", from, got, err)
		}
	}
	for _, from := range []string{"", "nobody", "<>"} {
		if _, err := parseSender(from); err == nil {
			t.Errorf("%q has a sender", from)
		}
	}
}

func TestSentAt(t *testing.T) {
	now := time.Date(2026, 11, 25, 12, 0, 0, 0, time.UTC)
	if got := sentAt("Wed, 25 Nov 2026 03:00:00 -0800", now); !got.Equal(now.Add(-time.Hour)) {
		t.Fatalf("%v", got)
	}
	for _, date := range []string{"", "soon", "Thu, 26 Nov 2026 03:00:00 -0800"} {
		if got := sentAt(date, now); !got.Equal(now) {
			t.Errorf("%q: %v", date, got)
		}
	}
}
