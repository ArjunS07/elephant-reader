package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"

	"elephant/internal/api"
	"elephant/internal/db"
	"elephant/internal/embed"
	"elephant/internal/ingest"
)

func main() {
	cmd := "serve"
	if len(os.Args) > 1 && len(os.Args[1]) > 0 && os.Args[1][0] != '-' {
		cmd = os.Args[1]
	}
	store, err := openStore()
	if err != nil {
		log.Fatal(err)
	}
	defer store.Close()

	switch cmd {
	case "serve":
		if err := serve(store); err != nil {
			log.Fatal(err)
		}
	case "seed":
		if err := ingest.Seed(context.Background(), store); err != nil {
			log.Fatal(err)
		}
		fmt.Println("seeded")
	case "sync":
		svc := ingest.New(store)
		svc.AfterSync = fillEmbeddings(store, embed.FromEnv())
		result, err := svc.Sync(context.Background(), "")
		if err != nil {
			log.Fatal(err)
		}
		fmt.Printf("synced %d unchanged %d failed %d added %d\n", result.Synced, result.NotModified, result.Failed, result.ItemsAdded)
		for _, item := range result.Errors {
			fmt.Println(item)
		}
	case "import":
		if len(os.Args) < 3 {
			fmt.Fprintln(os.Stderr, "usage: elephant import <file> [youtube|opml]")
			os.Exit(2)
		}
		format := ""
		if len(os.Args) > 3 {
			format = os.Args[3]
		}
		body, err := os.ReadFile(os.Args[2])
		if err != nil {
			log.Fatal(err)
		}
		result, err := ingest.ImportBytes(context.Background(), store, body, ingest.ImportOptions{Filename: os.Args[2], Format: format})
		if err != nil {
			log.Fatal(err)
		}
		fmt.Printf("added %d skipped %d total %d\n", result.Added, result.Skipped, result.Total)
	default:
		fmt.Fprintln(os.Stderr, "usage: elephant [serve|seed|sync|import]")
		os.Exit(2)
	}
}

func openStore() (*db.Store, error) {
	path := env("DATABASE_PATH", "data/elephant.db")
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return nil, err
	}
	zone := env("ELEPHANT_TIMEZONE", "America/Los_Angeles")
	loc, err := time.LoadLocation(zone)
	if err != nil {
		return nil, fmt.Errorf("ELEPHANT_TIMEZONE: %w", err)
	}
	return db.Open(path, loc)
}

func serve(store *db.Store) error {
	port := env("PORT", "8080")
	if port[0] != ':' {
		port = ":" + port
	}
	svc := ingest.New(store)
	if err := store.Once("repair_bare_titles_v1", func() error {
		n, err := ingest.RepairBareTitles(store)
		if n > 0 {
			log.Printf("repaired %d bare titles", n)
		}
		return err
	}); err != nil {
		log.Printf("repair titles: %v", err)
	}
	embedder := embed.FromEnv()
	svc.AfterSync = fillEmbeddings(store, embedder)
	handler := api.WithStatic(api.NewOptions(store, api.Options{
		Token:      os.Getenv("ELEPHANT_API_TOKEN"),
		Passphrase: os.Getenv("ELEPHANT_PASSPHRASE"),
		CORSOrigin: os.Getenv("ELEPHANT_CORS_ORIGIN"),
		Service:    svc,
		EmbedModel: embedder.ModelName(),
	}), env("STATIC_DIR", "dist"))
	// Starting means someone just opened the app: answer them first.
	time.AfterFunc(10*time.Second, svc.CatchUp)
	go svc.KeepFresh()
	return listen(newHTTPServer(port, handler))
}

// fillEmbeddings returns the after-sync step that embeds new items, or nil
// when VOYAGE_API_KEY is unset. Failures are logged: the feed still ranks
// with TF-IDF without them.
func fillEmbeddings(store *db.Store, client *embed.Client) func(context.Context) {
	if client == nil {
		return nil
	}
	return func(ctx context.Context) {
		ctx, cancel := context.WithTimeout(ctx, 5*time.Minute)
		defer cancel()
		n, err := client.Fill(ctx, store)
		if err != nil {
			log.Printf("embed: %v", err)
		}
		if n > 0 {
			log.Printf("embed: stored %d vectors", n)
		}
	}
}

func newHTTPServer(addr string, handler http.Handler) *http.Server {
	return &http.Server{
		Addr:              addr,
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       60 * time.Second,
		WriteTimeout:      60 * time.Second,
	}
}

func listen(server *http.Server) error {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	errCh := make(chan error, 1)
	go func() {
		errCh <- server.ListenAndServe()
	}()
	log.Printf("elephant listening on %s", server.Addr)
	select {
	case err := <-errCh:
		if err != nil && !errors.Is(err, http.ErrServerClosed) {
			return err
		}
		return nil
	case <-ctx.Done():
		// Wait until Shutdown finishes draining. Returning as soon as
		// ListenAndServe reports ErrServerClosed drops in-flight requests.
		// The bound stays inside Fly's 15s kill_timeout.
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		shutErr := server.Shutdown(shutdownCtx)
		if shutErr != nil {
			_ = server.Close()
		}
		listenErr := <-errCh
		if shutErr != nil {
			return shutErr
		}
		if listenErr != nil && !errors.Is(listenErr, http.ErrServerClosed) {
			return listenErr
		}
		return nil
	}
}

func env(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}
