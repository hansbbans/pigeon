# Pigeon

Pigeon is a Cloudflare Worker that turns incoming newsletter emails and external RSS feeds into reader-friendly Atom feeds.

Read with the web app, [PigeonReader for iOS](ios/PigeonReader/README.md) or the
[native Android reader](android/README.md). The Android guide covers building
the debug APK, sideloading it on a Boox and preparing a library for offline use.

This file is the current practical guide for how the app works and how to ship updates. It reflects the intended production setup for the next Cloudflare deploy.

## Target Production Setup

- Public app URL: `https://pigeon.hanscho.com`
- Health check: `https://pigeon.hanscho.com/health`
- Feed list: `https://pigeon.hanscho.com/feeds`
- OPML export: `https://pigeon.hanscho.com/feeds/opml`
- Incoming newsletter address: `rss@hanscho.com`
- Worker name: `pigeon`
- D1 database: `pigeon-db`
- Cron schedule: every five minutes (`*/5 * * * *`)

Important: `BASE_URL` must always match the real public URL of the app. For production, that should be the custom domain above. If this value points somewhere else, the app still runs, but it generates broken feed links.

## How The App Works

Pigeon is one Worker with three jobs:

1. Receive newsletter emails.
2. Store newsletters and RSS items in D1.
3. Serve those stored items back out as Atom feeds and a Google Reader style API.

### 1. Email Ingestion

Cloudflare Email Routing sends mail for `rss@hanscho.com` into the Worker's `email()` handler.

The email handler:

- parses the raw email with `postal-mime`
- detects forwarded mail from the trusted forwarder
- figures out which feed the message belongs to
- applies any feed routing overrides
- stores the feed and item in D1

Main files:

- `src/email-handler.ts`
- `src/normalize.ts`
- `src/routing-rules.ts`

### 2. RSS Subscription And Refresh

Pigeon also supports normal RSS and Atom feeds, including public YouTube channel feeds.

Those feeds can be added through:

- `POST /feeds/subscribe`
- the Google Reader compatible quick-add endpoints used by Reeder and similar apps

Subscribed RSS feeds are stored in the same `feeds` table as email-based feeds, but marked as `source_type = 'rss'`.

New subscriptions immediately import up to three newest distinct stories as unread. Later refreshes admit new stories while keeping the initially skipped backlog out of the library. Adding an existing subscription again preserves its read state and does not repeat the initial import.

For YouTube, add a complete public channel URL such as `https://www.youtube.com/@GoogleDevelopers`, a `/channel/UC...` URL, or the channel's official Atom URL (`/feeds/videos.xml?channel_id=...`). Pigeon discovers the published feed, recognizes alternate URLs for the same subscription, and keeps each video's description, original YouTube URL, and thumbnail. New videos arrive through the existing scheduled feed refresh.

The native Add Feed screen also looks up YouTube handles such as `mkbhd` or `@mkbhd` and lets the reader select the matching channel before adding it. Handle lookup uses the channel's published Atom feed and needs no YouTube API key. The authenticated `GET /feeds/youtube/search?q=...` endpoint also supports broader channel-name searches when the Worker has a `YOUTUBE_API_KEY` secret with YouTube Data API v3 enabled. Configure that secret with `npx wrangler secret put YOUTUBE_API_KEY`; never put the key in the app or commit it. Search uses YouTube's official channel-search API, returns at most eight channels, and briefly caches repeated queries. Without the key, lookup is limited to exact handles and channel URLs.

Both readers show YouTube's embedded player for video entries, with standard playback controls, fullscreen, and an Open in YouTube fallback. Playback starts when the viewer presses Play. The native player stops when the reader closes or the app goes into the background. Videos require an internet connection; saved descriptions remain available offline.

Every five minutes, the Worker's `scheduled()` handler:

- finds RSS feeds that are due for refresh and takes the five most overdue (the Free plan's per-run database allowance), which caps refreshing at 60 feed polls an hour
- fetches them with conditional requests when possible
- parses the response
- deduplicates items
- updates feed metadata like counts, fetch timestamps, and last item time
- schedules the feed's next poll by how recently it published: about every 30 minutes for a feed with an item from the last two days, hourly within two weeks, every two hours within two months, and every four hours after that. Failing feeds back off from the hourly interval instead.

On the first successful scheduled run of each UTC day, the same handler also advances bounded retention work for up to five feeds. It removes at most 500 old read article bodies and 500 old refresh records per feed while preserving unread, starred, and the newest 200 article bodies.

Main files:

- `src/subscribe.ts`
- `src/rss-fetcher.ts`
- `src/rss-parser.ts`
- `src/cron-handler.ts`

### 3. Feed Serving

The `fetch()` handler serves multiple kinds of output:

- `/health` returns `ok`
- `/feeds` returns a JSON list of feeds
- `/feeds/opml` returns an OPML export
- `/feed/:feed_key` returns an Atom feed
- `/accounts/ClientLogin` and `/reader/api/0/*` provide a Google Reader style API
- `/api/greader.php/*` supports FreshRSS and Reeder style paths
- `/app/session/login`, `/app/session/restore` and `/app/session/logout` sign the web app in and out. The web app gets a signed token that expires after 30 days instead of the permanent API token. "Keep me signed in" also stores that token in an HttpOnly cookie scoped to `/app/session`. Each visit swaps the cookie for a fresh token and pushes its expiry 30 days out. Changing `API_PASSWORD` signs every web session out (`src/web-session.ts`).

Feed endpoints are public. The subscription and Google Reader style management endpoints use `API_PASSWORD`.

Main files:

- `src/index.ts`
- `src/feed.ts`
- `src/opml.ts`
- `src/greader.ts`
- `src/api-auth.ts`

### 4. Reader clients

Pigeon includes two authenticated Reader clients backed by the Google Reader style API:

- `/` (for example `https://pigeon.hanscho.com`) is the browser Reader. `/app` still opens it for Home Screen installs and bookmarks made before it moved; in a browser tab the address changes to `/`. Its static assets, the service worker (`/app/sw.js`), the sign-in check (`/app/session`) and the status page (`/app/status`) keep their `/app/` paths. Offline reload uses a service worker registration scoped to `/`. Push notifications stay on the older `/app` registration, because a push subscription belongs to its registration and moving it would cut off existing subscriptions. It supports read/unread and stars with Undo, Starred and Today views, full-library search, read filters, chronological sorting, and scoped bulk read actions with Undo. Library management includes feed discovery, YouTube lookup, multiple folders, OPML preview/import, and stale-feed cleanup. For You adds recommendation scores, explanations, feedback, monitored topics, and personalization history/export/reset.
- `ios/PigeonReader` is the native iOS Reader. It supports the same navigation hierarchy, a dedicated Unread view with global counts, long-press multi-folder feed organization, leading-edge swipe back to the feed, boundary-swipe article navigation, configurable external-keyboard next/previous shortcuts, bounded folder/feed/Today loading with Load More, bulk Mark Above/Below triage, and Read It Later.

`extension/` is a browser extension for Chrome, Dia, Vivaldi and Safari on the Mac that saves the current page (extracted with Defuddle on the live tab) or a link to Read It Later through `POST /api/v1/saved`. See `extension/README.md`.

The browser reader offers newsletter content, extracted Reader mode, and a Website mode linking to the original in a separate tab. Reading settings include light/dark/sepia/system themes, typography, density, width, margins, keyboard shortcuts, and direct/ask/proxy image policies. Image policy applies to previews as well as article bodies. Read It Later saves a link from an article's right-click menu (`POST /api/v1/saved`); a link saved without content is fetched through the reader-source proxy, cleaned with Defuddle in the browser, and uploaded with `PUT /api/v1/saved/:id/content` when first opened.

Offline reading is opt-in through Settings. The public app shell is cached by a service worker; account-scoped article data and pending read/star edits live in IndexedDB. The account token is not stored in those databases. Offline search covers saved stories only. Queued edits retain stable mutation IDs until the server confirms them. Cleanup protects unread, starred, and pending content; browser storage limits or eviction can still remove local copies. Online connectivity is required for source extraction, saving and removing Read It Later links, remote images/video, subscription changes, and fresh recommendations.

The readers use authenticated `/reader/api/0/*` and `/api/v1/*` endpoints. Browser bulk actions enumerate the complete matching query and use idempotent mutation batches, preserving prior state for Undo and keeping cleanup neutral for recommendations. Search uses `/api/v1/browser/articles`; recommended and score ordering apply within For You.

Both readers' For You recommendations prioritize freshness and topic relevance across publishers. Both show the same ranked groups above 50 out of 100, with the best-scoring version first. Stars, saved links, More Like This and active reading of at least 15 seconds help learn interests across publishers. A story cannot teach its own topic match. Not Interested excludes the story and reduces related topic matches. A story passed over on its headline in the web reader (moved to with j or k and left within three seconds, marked read by When opened) mildly lowers its headline's topics: by at most 6 points per story, and not at all where stars or saves clearly favour its topics. A plain read no longer counts in a story's or source's favour. Publisher history gives no score bonus. The pool reserves a first pick per eligible feed, then favors the newest 100 stories and fills in rounds of up to 25 per feed, within 1,100 candidates. Learned topics filter web addresses and newsletter wrappers and discount terms shared by many candidates. Settings supports up to 20 monitored topics, stored through `PUT /api/v1/personalization` with a body such as `{"monitoredTopics":["AI","home gyms"]}`. Explicit topics use token and phrase overlap with aliases. The Recommended sort preserves the server's ranking; explicit reader-selected sorts remain available. Resetting personalization clears monitored topics and ranking history without changing read or starred states, stops learning from earlier saves without removing them, and supersedes older queued feedback while preserving feedback added after the reset began.

For You also uses the following signals and controls.

- Freshness depends on the individual headline and length. The freshness bonus halves after 18 hours for live results, 2½ days for news, 14 days for analysis, 60 days for research and 180 days for reference guides. Unclassified stories keep the previous decay.
- Local headline vectors link related words using a small starter vocabulary and recurring headline contexts. A story can match any of several interests, with the strongest positive and negative examples considered independently. No article text goes to a model provider. This works best when a subject has distinctive terms. For recognizable digests, Pigeon checks up to 12 sections in the first 8,000 characters and names the strongest matching section.
- For You groups matching article links and very similar headlines from different sources within three days. It lists up to four alternate versions. Reading or hiding the lead lets another version surface on refresh. **I already know this** also suppresses copies of the same normalized link on fresh rankings for the most recent 100 such choices.
- With positive history, **Exploring** can occupy the fifth spot in each complete group of ten. It can give a substantial story outside familiar topics six extra points if that clears the cutoff. Picks are stable for a given day and pool. Explicit sorts can move them.
- **Less about this topic** reduces similar matches. **Hide this story** only removes the one item. **Mute source in For You** leaves subscriptions and Unread intact. **More long-form analysis** promotes analysis and research of at least 800 words. Remove a preference from personalization history to undo it. Source mutes and the long-form preference appear first.


Native local checks, from `ios/PigeonReader`, are:

```bash
xcodegen generate
xcodebuild test -project PigeonReader.xcodeproj -scheme PigeonReader -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
xcodebuild build -project PigeonReader.xcodeproj -scheme PigeonReader -configuration Release -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
```

### 5. Database

The app stores feed metadata in `feeds` and content items in `items`.

Current schema version: `16`

Schema files:

- `04-storage/SCHEMA.sql`
- `04-storage/SCHEMA-V2.sql`
- `04-storage/SCHEMA-V3.sql`
- `04-storage/SCHEMA-V4.sql`
- `04-storage/SCHEMA-V5.sql`
- `src/migrations.ts` (the existing-database upgrade path)

Version `2` added RSS subscription support. Version `3` added feed icons. Version `4` added per-item original URLs so reader apps can open source posts. Version `5` added `feeds.site_url` so feed homepages stay separate from feed URLs.

Current deployments automatically apply pending migration work on the first database-backed request after a deployment. A stored schema version newer than `16` is rejected instead of being downgraded. The v12 legacy status/tag backfills, sync index and seed, and final version update run as one ordered transaction claimed by a single Worker. Version 13 adds indexed, once-daily retention batches and targeted starred, unread, and read indexes without repeating any legacy backfill. Version 14 replaces the item status trigger on databases created before it. Version 15 adds `items.content_version` and a covering unread index. Version 16 adds reading-length and saved-item metadata, on-request transcripts, and an index for the YouTube duration backfill. The legacy `SCHEMA-V2.sql` through `SCHEMA-V5.sql` commands below are recovery-only for databases that missed prior upgrades, not the normal current path.

## Runtime Settings

Current required runtime values:

- `API_PASSWORD` as a Cloudflare secret
- `BASE_URL`
- `ITEMS_PER_FEED`
- `TRUSTED_FORWARDER`

These are defined in:

- `wrangler.toml`
- Cloudflare Worker settings in the dashboard

If you change a variable in the dashboard, commit the same change in `wrangler.toml` so the repo stays aligned with production.

### Optional browser push delivery

Browser push is disabled until the Worker has a matching P-256 VAPID key pair and contact identity:

- `VAPID_PUBLIC_KEY`: base64url-encoded uncompressed public key (65 bytes).
- `VAPID_PRIVATE_JWK`: private EC P-256 JWK JSON, stored as a Cloudflare secret. Never commit it.
- `VAPID_SUBJECT`: an operator contact URL using `mailto:` or `https:`.

The authenticated capabilities endpoint reports whether the configuration is valid. Each browser opts in separately and selects its feeds. Subscription records are created lazily in D1; they expire after 90 days without renewal. Changing the VAPID key pair requires browsers to subscribe again.

Delivery runs with the feed refresh and uses only its remaining database budget. It is best effort: at most four browsers are considered per run, each at most once every 15 minutes, with one latest unread article from the preceding 24 hours per browser. Provider failures are not replayed, and busy refresh runs can defer notifications. This avoids notification floods but does not guarantee an alert for every article. Notification actions open the signed-in reader for confirmation; the service worker never receives the account token.

## Deploying Code Updates

This is the normal update flow when you change the app.

### 1. Make the code change

Edit the code in this repo and keep `wrangler.toml` aligned with the intended production setup.

### 2. Run local checks

From the repo root:

```bash
npm test
npm exec tsc --noEmit
```

### 3. Log into Cloudflare if needed

If Wrangler is not authenticated in your shell:

```bash
npx wrangler login
```

If you are deploying from a non-interactive environment, use a `CLOUDFLARE_API_TOKEN` instead.

### 4. Check whether the remote database needs a migration

Inspect the remote schema:

```bash
npx wrangler d1 execute pigeon-db --remote --command "SELECT value FROM _meta WHERE key = 'schema_version';"
npx wrangler d1 execute pigeon-db --remote --command "SELECT name FROM pragma_table_info('feeds') ORDER BY cid;"
```

For an existing database that missed a prior automatic upgrade:

- if `source_type` is missing, run `04-storage/SCHEMA-V2.sql`
- if `icon_url` is missing, run `04-storage/SCHEMA-V3.sql`
- if `original_url` is missing from `items`, run `04-storage/SCHEMA-V4.sql`
- if `site_url` is missing from `feeds`, run `04-storage/SCHEMA-V5.sql`

Commands:

```bash
npx wrangler d1 execute pigeon-db --remote --file=./04-storage/SCHEMA-V2.sql
npx wrangler d1 execute pigeon-db --remote --file=./04-storage/SCHEMA-V3.sql
npx wrangler d1 execute pigeon-db --remote --file=./04-storage/SCHEMA-V4.sql
npx wrangler d1 execute pigeon-db --remote --file=./04-storage/SCHEMA-V5.sql
```

Do not run `SCHEMA.sql` on top of an older live database unless you are initializing a brand-new database.

### 5. Deploy both Workers

```bash
npm run deploy
```

That updates the private recommendation helper first, then the public `pigeon` Worker. See [the recommendation architecture](01-architecture/ARCHITECTURE.md) for snapshot storage, expiration, and rollback details.

For the first deploy that attaches `pigeon.hanscho.com`, keep these Cloudflare-side checks in mind:

1. `wrangler.toml` already declares the custom domain route.
2. The `pigeon.hanscho.com` hostname must not already have a conflicting DNS record in Cloudflare. Cloudflare's custom-domain flow refuses hostnames with an existing CNAME record.
3. Email Routing for `rss@hanscho.com` stays separate from the HTTP custom domain and does not need to change unless the Worker binding itself was never connected.

### 6. Verify production immediately after deploy

Check the public endpoints:

```bash
curl https://pigeon.hanscho.com/health
curl https://pigeon.hanscho.com/feeds
```

Watch logs if needed:

```bash
npx wrangler tail pigeon
```

If the deploy touched email handling, send a real test email to `rss@hanscho.com`.

If the deploy touched RSS fetching, wait for the next cron run (every five minutes) or trigger the logic manually by testing the relevant code path before relying on production.

## Deploying Setting Changes Only

If the code is already live and you only need to change runtime values such as `BASE_URL`:

1. Update the value in the Cloudflare dashboard.
2. Confirm the live output changed.
3. Mirror the same change in `wrangler.toml`.
4. Commit that repo change.

If you are changing the public hostname itself, commit the `wrangler.toml` route change and deploy the Worker. A dashboard-only variable edit is not enough for the first custom-domain attachment.

## Common Gotchas

- `BASE_URL` drift breaks feed links even when the Worker itself is healthy.
- Email routing is configured in the Cloudflare dashboard, not just in `wrangler.toml`.
- The Worker can be healthy on `workers.dev` even if your custom domain is missing or misconfigured.
- Custom domain creation can fail if `pigeon.hanscho.com` already has a conflicting DNS record in Cloudflare.
- Direct deploys from this repo require Wrangler auth in the current shell.
- D1 rows have size limits, so large message bodies may be trimmed before storage.

## Useful Files

- `wrangler.toml`: Worker name, D1 binding, vars, cron
- `src/index.ts`: request routing, email entrypoint, cron entrypoint
- `src/email-handler.ts`: newsletter ingestion
- `src/subscribe.ts`: external RSS subscription endpoint
- `src/rss-fetcher.ts`: RSS refresh logic
- `src/greader.ts`: reader-compatible API
- `src/browser-app.ts`: authenticated browser Reader shell and client
- `ios/PigeonReader/project.yml`: authoritative native iOS project definition
- `ios/PigeonReader/PigeonReader/`: native Reader app
- `extension/`: browser extension for Chromium browsers and Safari (save to Read It Later)
- `04-storage/SCHEMA.sql`: current schema
- `09-deployment/DEPLOYMENT.md`: older deployment notes

## Canonical Public URL

After the custom domain deploy succeeds, the correct public base URL is:

`https://pigeon.hanscho.com`
