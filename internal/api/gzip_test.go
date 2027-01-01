package api

import (
	"compress/gzip"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestCompress(t *testing.T) {
	body := map[string]string{"text": strings.Repeat("the night shift ", 2000)}
	handler := compress(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/png":
			w.Header().Set("Content-Type", "image/png")
			_, _ = w.Write([]byte("png"))
		case "/none":
			w.WriteHeader(http.StatusNoContent)
		default:
			writeJSONCached(w, r, body)
		}
	}))
	get := func(path string, header ...string) *http.Response {
		r := httptest.NewRequest(http.MethodGet, path, nil)
		for i := 0; i+1 < len(header); i += 2 {
			r.Header.Set(header[i], header[i+1])
		}
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		return w.Result()
	}
	plain, _ := io.ReadAll(get("/").Body)
	res := get("/", "Accept-Encoding", "gzip")
	if res.Header.Get("Content-Encoding") != "gzip" || res.Header.Get("Content-Length") != "" {
		t.Fatalf("headers %v", res.Header)
	}
	packed, _ := io.ReadAll(res.Body)
	if len(packed)*10 > len(plain) {
		t.Fatalf("%d of %d bytes", len(packed), len(plain))
	}
	zr, err := gzip.NewReader(strings.NewReader(string(packed)))
	if err != nil {
		t.Fatal(err)
	}
	if got, err := io.ReadAll(zr); err != nil || string(got) != string(plain) {
		t.Fatalf("round trip %v", err)
	}
	tag := res.Header.Get("ETag")
	if again := get("/", "Accept-Encoding", "gzip", "If-None-Match", tag); again.StatusCode != http.StatusNotModified || again.Header.Get("Content-Encoding") != "" {
		t.Fatalf("revalidation %d %v", again.StatusCode, again.Header)
	}
	if res := get("/png", "Accept-Encoding", "gzip"); res.Header.Get("Content-Encoding") != "" {
		t.Fatal("image compressed")
	}
	if res := get("/none", "Accept-Encoding", "gzip"); res.StatusCode != http.StatusNoContent || res.Header.Get("Content-Encoding") != "" {
		t.Fatal("empty response compressed")
	}
}
