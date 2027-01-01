# elephant

_As a hobbyist project, this codebase is entirely written for agents and by agents. The documentation below, too, is agent-written. Ask me irl if you want to learn more about this project_!

A reading client for papers, newsletters, RSS, and the links you meant to finish. The interface is a Vue 3 + Vite app. The API and SQLite database are a Go server.

## Run locally

Install dependencies once, then start the complete local stack:

```bash
npm install
npm run dev
```

`npm run dev` builds the deployment Go binary, migrates and seeds `data/elephant-dev.db`, starts the API on `:8080`, waits for its health check, and then starts Vite on `:4731`. Vite proxies `/v1` to that API. Open `http://127.0.0.1:4731`.

The development database is a persistent SQLite database using the production schema, migrations, WAL mode, FTS index, and API. Browser storage is not used as a second database. Set `DATABASE_PATH` to use another SQLite file.

Production is one process. Build the UI, then serve it from the Go binary:

```bash
npm run build
STATIC_DIR=dist go run ./cmd/elephant seed
STATIC_DIR=dist go run ./cmd/elephant serve
```

`seed` loads the sample library. It is idempotent: running it again refreshes sample documents and does not reset reading state already stored for those items. `sync` fetches enabled RSS, Atom, podcast, YouTube, and Hacker News sources with 4 workers. Unchanged feeds return 304 and are not parsed again. Hacker News stories open in the reader: the first open fetches the linked page and extracts its article on the server (`internal/ingest/article.go`), and a page with no article (a PDF, a paywall) opens on the web from then on. Ask HN posts open on HN.

```bash
elephant import subscriptions.opml
elephant import takeout.csv youtube
```

An Instapaper CSV export becomes items in an `Instapaper` source. Unread rows go to Later, Archive rows are marked read, and the save time becomes the item date. Each page is fetched and run through the Chrome extension's extractor in jsdom, so articles open in the reader. Pages it can't read (PDFs, paywalls, X, YouTube) stay as links. The script calls `/v1/ingest`, so it works against a running server, and re-running it updates items in place. `--links-only` skips fetching:

```bash
node scripts/import-instapaper.mjs instapaper-export.csv          # dry run
ELEPHANT_API_TOKEN=... node scripts/import-instapaper.mjs instapaper-export.csv --send
```

YouTube Takeout CSV rows become Video sources. Overcast OPML rows become podcast sources, whose episodes open their show notes in the reader. Other OPML outlines become RSS sources. A feed URL that already exists is skipped.

## Reading offline and fonts

The reading fonts are served from `public/fonts` (the server's CSP allows no third-party styles or fonts). `node scripts/fetch-fonts.mjs` downloads fresh copies from Google Fonts. In production a service worker (`public/sw.js`) keeps the app shell, the fonts, and every article you open readable offline, and the Later queue's articles download in the background when the browser is idle. Signing out clears them.

## Deploy on Fly.io

The app is one shared-cpu-1x Machine with 256 MB of RAM and 256 MB of swap in `lax`, a 1 GB volume at `/data`, and machines that stop when idle (`min_machines_running = 0`). `GOMEMLIMIT` is `180MiB` and `kill_timeout` is 15s so a deploy can drain in-flight requests. That stays inside the $5/mo Free allowance. The Fly app name is `elephant-reader-arjun`. Deploy with a single Machine so the SQLite file on `elephant_data` is not split across hosts:

```bash
fly launch --no-deploy
fly secrets set ELEPHANT_API_TOKEN=...
fly secrets set ELEPHANT_PASSPHRASE=...
fly deploy --ha=false
```

Pushes to `main` deploy on their own: `.github/workflows/deploy.yml` runs `flyctl deploy --remote-only --ha=false`, one deploy at a time. It needs a `FLY_API_TOKEN` repository secret from `fly tokens create deploy -a elephant-reader-arjun`. Run it by hand from the Actions tab to redeploy without a commit.

`GET /v1/health` is the HTTP check and stays open. The browser signs in with `POST /v1/session` using either `ELEPHANT_PASSPHRASE` or `ELEPHANT_API_TOKEN`, then sends the `HttpOnly` session cookie for 30 days; **Sign out** is in the Aa menu. CLI, extension, and server-to-server calls send `Authorization: Bearer <ELEPHANT_API_TOKEN>`. The token is not baked into the frontend bundle.

There is no second worker. Seed and feed sync run on the same Machine, against the volume:

```bash
fly ssh console -C "/app/elephant seed"
fly ssh console -C "/app/elephant sync"
```

Feeds refresh on their own. While the Machine is awake, the server checks every 15 minutes and syncs once the newest fetch is older than `ELEPHANT_SYNC_INTERVAL` (30 minutes by default); waking from sleep starts the same check. While it sleeps, `.github/workflows/sync.yml` wakes it every hour with `POST /v1/sync` and polls `/v1/sync/status` until the sync finishes, so Fly does not stop the Machine mid-sync. The workflow needs an `ELEPHANT_API_TOKEN` repository secret. Unchanged feeds answer 304, so frequent checks are cheap. Sync all on the Sources page and `elephant sync` over SSH still work any time.

```bash
go test ./...
go build ./...
npm run build
```

## Feed order

The feed has two orders, switched with the order icon in the feed header (remembered per browser). Newest is plain time order. Mixed (`GET /v1/feed?order=mixed`) spreads the day out so one busy source, such as Hacker News, doesn't fill the top in long runs. `internal/rank` builds the list one slot at a time: each item scores on recency, HN points (as a percentile within the day), and a pull toward its source's share of the day, minus penalties for being similar to the last few items or sharing their source. Nothing is hidden, and a single-source view stays newest first.

Similarity uses item embeddings when `VOYAGE_API_KEY` is set. They are stored in `item_embeddings` after each sync, newest items first, at most 2,000 per sync, within `ELEPHANT_EMBED_MONTHLY_TOKENS`. Until every item in a day has one, that day uses TF-IDF vectors computed on the fly.

### Learning from what you keep

Mixed also learns from your history. Each source gets a weight from how often you act on what it shows: Favorites count 3, Later 2, a read past 30% 1.5 and a shorter read 0.5, with actions halving in weight every 30 days, over the last 60 days of items. A source's rate is smoothed toward the average (as if it had 10 more items at that rate), and the weight is 0.4·log2(rate / average), capped at ±0.5. The **↑ / ↓** marks on the Sources page add ±0.6 on top (stored as `config.rank`); pressing the same mark again clears it.

Items also score on topic: up to 300 favourited, saved or well-read items form your taste, and each item's closeness to them (the mean of its top 3 cosines, on embeddings when the day and your taste items have them, else TF-IDF) becomes a percentile within the day and adds up to 0.8. Every 10th slot ignores taste, so new topics still get through. Learned weights refresh every 10 minutes; marks apply at once. **Learned** on `/tune` lists the sources the feed currently lifts or lowers.

### Tuning

`/tune` shows two unread items from different sources from the last 21 days. Press `A` or `B` (or click) for the one you'd rather read; `=` or **Skip** draws a new pair. Sources you have picked between least come up most, and an item is never shown twice. Each pick adds the winner to your taste items for topic affinity and moves both sources' weights by `0.5·(wins − losses)/(wins + losses + 3)`, on top of the weights learned from Read, Later and Favorites, decaying with the same 30-day half-life. Picks apply to the Mixed feed at once and are kept in `item_picks`. **Learned** lists the per-source weights. Spacing and mix (recency, topic and source spread, pacing, HN share) stay at the hand-set defaults in `rank.DefaultKnobs`.

## Newsletters by email

Every newsletter is sent to one address. The first email from a sender creates a Newsletters source named after them, and later ones land there (`sources.email_alias` holds the sender). Pausing a source drops its mail without bouncing it; to stop a newsletter for good, unsubscribe before deleting its source. Confirmation emails arrive in the feed like any other, so the link to finish a signup is there.

Mail comes in through [CloudMailin](https://www.cloudmailin.com/plans), whose free plan gives an address without a domain (10,000 emails a month, 512 KB each):

1. Create a CloudMailin address with the target `https://elephant:<ELEPHANT_INBOUND_TOKEN>@elephant-reader-arjun.fly.dev/v1/inbound/email` and the format **JSON (Normalized)**.
2. `fly secrets set ELEPHANT_INBOUND_TOKEN=... ELEPHANT_INBOX=<address>@cloudmailin.net`. Use a URL-safe token, such as the output of `openssl rand -hex 24`.

Add source → Newsletters then shows the address to copy. Any service that posts the same JSON works, such as a Cloudflare Email Worker on your own domain.

## Chrome extension

`chrome-extension/` sends the current page to elephant, to read later or to read now. Load it unpacked from `chrome://extensions`, then enter the server URL and `ELEPHANT_API_TOKEN` on its settings page. It uses `POST /v1/ingest` with the bearer token and needs no server changes or CORS setting. Details are in `chrome-extension/README.md`.

## Environment

| Variable | Default | |
| --- | --- | --- |
| `PORT` | `8080` | HTTP port |
| `DATABASE_PATH` | `data/elephant.db` | SQLite file |
| `ELEPHANT_API_TOKEN` | unset | Bearer token for CLI and server-to-server calls. Also the browser passphrase when `ELEPHANT_PASSPHRASE` is unset |
| `ELEPHANT_PASSPHRASE` | unset | Browser passphrase checked by `POST /v1/session`. Falls back to `ELEPHANT_API_TOKEN` |
| `ELEPHANT_INBOUND_TOKEN` | unset | Basic auth password the mail service sends to `POST /v1/inbound/email`. It opens no other route |
| `ELEPHANT_INBOX` | unset | The address newsletters are sent to, shown under Add source |
| `ELEPHANT_CORS_ORIGIN` | unset | Optional allowed browser origin. Same-origin requests need nothing, and `*` is ignored |
| `ELEPHANT_TIMEZONE` | `America/Los_Angeles` | Timezone for `published_day` |
| `ELEPHANT_SYNC_INTERVAL` | `30m` | How stale feeds may get before the running server syncs them. A Go duration, at least `5m` |
| `ELEPHANT_MAX_ITEMS_PER_FEED` | `25` | Most items a feed sync keeps from one feed |
| `ELEPHANT_BACKFILL_DAYS` | `60` | How far back a feed's first sync reaches |
| `ELEPHANT_SYNC_ON_START` | on | Set to `0` to turn off background syncing: the startup catch-up and the periodic check |
| `STATIC_DIR` | `dist` | Built frontend. Missing directory still serves the API |
| `VOYAGE_API_KEY` | unset | Turns on item embeddings (Voyage `voyage-4-lite`, 512 dimensions) for the Mixed feed order. Unset, Mixed uses TF-IDF instead |
| `ELEPHANT_EMBED_MONTHLY_TOKENS` | `20000000` | Most tokens sent to the embeddings API per calendar month (UTC). 20M is about $0.40 at $0.02 per 1M; the feed uses well under 1M |

## Layout

- `cmd/elephant` starts `serve`, `seed`, `sync`, or `import <file> [youtube|opml]`
- `internal/db` opens SQLite in WAL mode, migrates, and keeps the FTS5 index in sync. Folders are feeds: `folder_rules` send a source, or every source of a type, into a folder, and `item_folders` stores which items each folder holds. Inbox starts with a rule for every type, so it matches the old All feed. A rule can cap a folder at N items a day or a week: after each sync (and after `/v1/ingest`) the best-scoring items fill the open day or week, items already shown (`POST /v1/folders/{id}/seen`) or acted on keep their place, and a period is frozen 6 hours after it ends
- `internal/api` is the `/v1` HTTP API and the SPA fallback
- `internal/ingest` upserts items, parses feeds, and accepts newsletter mail
- `internal/content` converts article HTML to the stored markdown (CommonMark with tables) for feeds, newsletters, the extension, and imports. Fixtures and expected output are in `internal/content/testdata`; after a deliberate change run `go test ./internal/content -update` and review the diff
- `internal/model` is the JSON contract the UI mirrors in `src/types.ts`
- `src/api.ts` holds the frontend's `/v1` calls; the offline cache (`src/lib/offline.ts`) and the sources export link fetch directly
- `chrome-extension` is the Chrome extension that sends pages to Later or opens them in the reader. See `chrome-extension/README.md`
- `apple` is the native iOS and Mac apps, the iOS share extension, and `ElephantKit`, the Swift package they share, in one Xcode project. See `apple/README.md`
