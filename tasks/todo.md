# Android library sidebar and editorial views

- [x] Replace the tile home with a collapsible tablet sidebar. Keep a single pane for narrow windows.
- [x] Match the iPad view order, folder disclosure, unread counts and local seven-day window.
- [x] Connect Daily Edition, Best Links and followed Stories to the existing API.
- [x] Check saved links, reader return paths and account boundaries. Run Android tests, lint and APK builds.

Review covered signed-in navigation, large text, stale saves and editorial citations outside the local snapshot. Review found a race when sync added a header during an article download. The fix fills in the missing text while preserving newer metadata. Four regression tests passed five consecutive runs. The Android build passed 31 unit tests and lint with 15 existing warnings. Both APKs built. Device tests compiled only. Physical Boox and live service checks remain.

# CI scope and runner contention (2026-12-25)

- [x] Measure the most recent 25 Actions runs and inspect failed jobs.
- [x] Gate Android and extension checks separately, cache dependencies and use shared iOS actions.
- [x] Reproduce the Unread fixture race and lingering extension timers, then verify the fixes.
- [x] Check mixed changes, missing results, cloud fallback, simulator ownership and release evidence.

Review found that iOS also bundles reader HTML fixtures. They now select both Worker and native tests. Local checks covered the shared v1 contracts, shell helpers, smoke dry runs, both npm packages and TestFlight fixtures. Live Mac, cloud and Android execution remain for CI.

# Android reader and shared state (2026-12-24)

- [x] Audit Worker, web and iOS state. Open the [sync design](https://github.com/hansbbans/pigeon/pull/280) first.
- [x] Add the authenticated position and settings exchange. Test conflicts, retries and old clients.
- [x] Connect browser and iOS restoration and explicit settings edits. Verify offline and account boundaries.
- [x] Build the Kotlin reader, check e-ink paging and offline replay, and provide a [sideloadable debug APK](../android/README.md).

Review covered reused row IDs, automatic restoration, stale offline edits, late replies and device-only privacy settings. The Android 12 emulator covered page turns and offline restart. Physical Boox and iPhone checks remain before release.

# Editorial features on iOS (2026-12-19)

| Feature | API on main | Web | iOS on `claude/ios-features-1-4` |
| --- | --- | --- | --- |
| Daily Edition | Merged #268 | PR #272 | Budget, coverage, progress, saving and completion |
| What’s New | Merged #267 | PR #272 | Attributed changes and repeat coverage in the reader |
| Best Links | Merged #270 | PR #272 | Time windows, commentary, citing issues and Read It Later |
| Followed Stories | Merged #269 | PR #272 | Article and manual follows, cadence, status and timelines |

Reviewed the native requests against the Worker contracts and kept editorial reading separate from feed selection. Pigeon Claude on iOS 26.5 passed 1,222 unit tests, three existing smoke tests and two editorial UI tests with zero first-party warnings. UI tests used preview data. No deployment or TestFlight release.

# CI lanes: Xcode Cloud first, the Mac as fallback (2026-12-19)

Branch `claude/xcode-cloud-lane`, worktree `~/code/pigeon-xcode-cloud-lane`. Hans wants pull-request iOS checks to run on Xcode Cloud and fall back to the `pigeon-ci` Mac when Xcode Cloud gives no verdict (for example when the free hours run out). How it works: `CLAUDE.md`, "CI lanes".

- [x] GitHub side: lane variables, the `cloud` wait job, fallback to the Mac in the same run, the gate (`ci_scope.py` calls the shared `.github/scripts/ci_lane.py`), the release check, tests. Nothing changes until the variables are set.
- [ ] PR, CI, review, merge.
- [ ] Hans: create the Xcode Cloud workflow "PR checks" in Xcode (first-time setup cannot be done by API).
- [ ] Smoke-only selection for Xcode Cloud: its Test action runs a scheme or a test plan, so today it would run all 104 UI tests instead of the 11 in `.github/ios-smoke-ui-tests.txt`. Build a second scheme or a test plan from that list, and prove on a real cloud build that exactly those tests ran.
- [ ] First cloud build: put the check names in `XCODE_CLOUD_CHECKS`, fix `ios/PigeonReader/ci_scripts/` as needed, run the drills (no build falls back to the Mac and passes, a failing test is red, a cancelled build falls back, five green runs), then `IOS_CI_LANE=cloud`.

# X posts and X Articles in Read It Later (2026-12-19)

Branch `claude/x-articles`, worktree `~/code/pigeon-x-articles`. Report: Hans shared an X post (Elad Gil, "AI 10X acceleration in 2027") from the iOS share sheet and it "didn't save"; he wants the X Article behind a post, not just the post.

- [x] Live check: the save reached production (13:39 UTC, `extraction_state = pending`, no body). X answers the app's fetch with its "JavaScript is not available" page, so Defuddle's sync parse finds 0 words and every attempt fails.
- [x] Defuddle 0.19.6 already renders X posts and X Articles from FxTwitter's JSON, but only in `parseAsync()` with network access. iOS now fetches `api.fxtwitter.com/<handle>/status/<id>` itself and hands the JSON to `parseAsync()` through a `fetch` that answers only that request (the extraction shell's CSP still blocks real requests).
- [x] Tests: article fixture, short post, failed lookups, link matching (red before, green after); live run against the real post 5 of 5: 2,926 words, 24 headings, 13 images.
- [x] Review fixes: Defuddle gets `x.com/<handle>/status/<id>` whatever form the link took (`/statuses/` gave 0 words before); a short link (t.co) that lands on a post reads the post; the test payload lives in the test file, so CI runs the iOS job when it changes.
- [ ] PR, CI, merge. Then a TestFlight build so the phone picks up the stuck save on its next sweep.
- [ ] Follow-up (not in this PR): the web app extracts saved links the same way and also fails on X posts.

# Web: For You count in the sidebar (2026-12-16)

Branch `claude/web-for-you-count`, worktree `~/code/pigeon-web-for-you-count`. Report: Hans sees For You articles in the web app but no number beside For You in the sidebar (iOS has one). Design: `docs/superpowers/specs/2026-12-16-web-for-you-count-design.md`.

- [x] Failing tests: count after background load, after opening For You, after marking read/unread, exclusions, blank before known (`test/browser-for-you-count.test.ts`).
- [x] Sidebar shows For You's unread count; background pool request 3 s after the first list loads; refresh rules.
- [x] `npm run check` (1,436 pass), new tests 5 of 5 runs, `npm run visual:check` OK.
- [x] Review fixes: a pool answer that left before a read change (e.g. Mark all as read on stories this page never loaded) no longer undoes it; topic change drops the old answer and asks again; muting a source asks again; one-minute wait after a failed request, none while offline. Four tests, each failing before the fix. `npm run check` 1,440 pass.
- [x] Second review: a mute while the background request is out now takes effect (the old answer is kept as stale and a new request goes out); a list refresh that left before a read change no longer resets that story's read flag in the list either. Two tests, each failing on the version it fixes. `npm run check` 1,442 pass.
- [ ] PR #262: CI, merge, deploy, confirm on the live site.

# Paywall label on every list (2026-12-13)

Branch `claude/paywall-flag`, worktree `~/code/pigeon-paywall-flag`. Report: a Knicks Film School teaser ("Untenable") showed no Paywall label.

- [x] Live check: production detects this article and flags it in every answer that carries its text. The gap is answers without text (library listing, For You `content=none`, pruned articles), which said nothing about paywalls.
- [x] Schema 19: `items.is_paywalled` (NULL = not computed) and a partial index for the backfill. Not part of the article sync trigger, so filling it in creates no sync events.
- [x] Every writer of an article body stores the flag (email, RSS, saved articles); a flag-only difference never rewrites a row or raises `content_version`.
- [x] Every answer reports the stored flag when there is one and reads the body otherwise; answers without a body send it only when it is stored.
- [x] Cron backfill for older articles, newest first, 25 rows or 192 KB of bodies per run.
- [x] Web: For You rows and list fields keep the flag.

# Performance loop: app and feed speed (2026-12-05, until 15:00)

Goal: make the apps and feeds much faster, measured on production-shaped data. One PR per outcome.

- [x] Starred unread lists use the starred index: 2,898 rows read to 14 (#240).
- [x] For You without bodies (`content=none`): 21 requests and about 47 MB to 1 request and 0.64 MB of metadata (#241). Web client: #245. iOS client: #242.
- [x] FeedBlitz feeds stop rewriting posts on every poll. Marginal Revolution posts were rewritten about 11 times each (up to 20), and each rewrite made every client download them again. Now 0 rewrites, and the feed is 31% smaller (#244).
- [x] Topic tokenizer skips its A.I. and email patterns when a text has no "a.i": about 2x faster on real text (#246).
- [x] iOS HTML sanitizer scans bytes: 21.6x faster in release builds, 8.3x in debug, with byte-identical output (#243). Needs Hans's approval: it is sanitizer code.
- [x] Web and Atom rendering skips class, id and pixel patterns a page never mentions: 1.9 to 1.0 ms a story, with identical output on 100 production newsletters (#247).
- [x] Sync and `library/articles` send each body's `contentVersion`, so iOS For You reuses synced bodies instead of downloading the pool again, about 50 MB on a fresh launch (#248).

## Review
- Nothing is live until `npm run deploy`. Production runs Worker 8e7f3f94 (d67eb5b). The iOS changes need a TestFlight build.
- Measured but not changed:
  - `GET /` costs about 28 ms of CPU on a cold isolate. That is mostly the first compile of the inline scripts; the JavaScript ETag hash adds 3 to 5 ms.
  - Inbound email costs 29 to 67 ms of CPU, mostly postal-mime.
  - Rendered bodies cost about 1 ms each after #247.
- Recommended next, a one-way schema change: the reader stream ids query (`selectStreamRowIds`, unread reading list) averages 165 ms in D1 insights. A cold read of 1,001 unread rows took 98 ms; warm, it takes 6 ms. Its columns sit after `html_content`, so each row walks overflow pages. A partial covering index `ON items(received_at DESC, feed_key, is_starred, content_version) WHERE is_read = 0` would read the index only.
- Follow-up from the #243 security review: the existing `escapeAttribute` leaves a `"` followed by a combining mark unescaped. It is pre-existing and is neutralised today by the second sanitize pass in `__pigeonRender`. Fix by sending every attribute value through the byte-escaping path.
- Two browser-harness timing tests (`j across a window boundary`, the For You window tests) are sensitive to load on the shared Mac when its load average is over 200.

# Web app: stay signed in (started 2026-11-29)

Branch `claude/remember-login`, worktree `~/code/pigeon-remember-login`.

- [x] Worker: signed, expiring web session tokens (`ws1.<exp>.<nonce>.<hmac>`, 30 days, HMAC keyed by `API_PASSWORD`) accepted by `requireApiAuth` next to the permanent token.
- [x] Worker: `POST /app/session/login` (password + remember), `/restore` (HttpOnly cookie, rolls 30 days), `/logout` (clears cookie). Cookie `__Secure-pigeon-session`, `Path=/app/session`, `SameSite=Strict`, so it never authenticates the API itself.
- [x] Worker: `/reader/api/0/token` echoes the caller's token instead of the permanent one, so a web token cannot be traded up.
- [x] Web: sign in through `/app/session/login`; "Keep me signed in" checkbox (on by default); restore from the cookie when the tab has no token; sign-out and "Clear saved session" clear the cookie.
- [x] Web: account identity (reading positions, offline library, push key) from the server's `accountHash` (same value as before: SHA-256 of the permanent token), so existing local data stays.
- [x] Tests first for each; `npm run check`; `npm run visual:check`.

## Review
- Worker suite 1322 tests (2 skipped) green 8 runs in a row; typecheck clean. Two older timing flakes (`j across a window boundary`, `unread uses bounded windows`) also fail on main under load; not touched here.
- `npm run visual:check` passed, signed-in pages included, which now sign in through the new route.
- Real Chromium against a local Worker: 18 checks (cookie attributes, script can't read it, 5 reopened tabs, sign-out, no-remember, forged cookie, wrong password), a new browser process from saved cookies, and a Worker restart. All passed.
- Not covered: a signed-out tab while offline can't clear the cookie, so the next online visit signs in again.

# Feed loading: fixes from the NetNewsWire comparison (started 2026-11-22)

Three branches, one outcome each. Committed locally; nothing is pushed.

- [x] Worker (`claude/perf-worker-sync-hygiene`, `~/code/pigeon-perf-worker`): a poll writes a feed sync row only when the site or source URL changes; `max-age` capped at 5 hours.
- [x] Web (`claude/perf-web-first-load`, `~/code/pigeon-perf-web`): sign-in check uses `GET /app/session` (no database) instead of `/app/status`.
- [x] iOS (`claude/perf-ios-store`, `~/code/pigeon-perf-ios`): a sync page reads the outbox once, not once per article.
- [x] iOS: the selected list shows from a scoped snapshot at launch while the whole library is read; a read or star change in that window makes the preparation read the store again instead of leaving hydration for a later one.
- [x] iOS: feed icons decoded once at 96 px and kept in memory (`FeedIconStore`); `URLCache.shared` raised to 150 MB on disk so thumbnails and icons survive a relaunch.
- [x] iOS: the next reader web view is made ahead of time (`ReaderWebViewPool`). Each story still gets its own view and data store.

## Review
- Worker suite and typecheck green on both Worker branches. iOS: 1,107 unit tests, the 9 smoke UI tests and 6 UI tests that tap links and images inside the article web view, all green on `Pigeon Claude`.
- Baseline from the existing benchmarks (simulator, loaded Mac): reading a 5,344-article, 61 MB cache takes about 550 ms; a toggle's enqueue about 2 ms. No after-numbers on a device yet.
- Not measured: the launch preview and the web view prewarm on a real phone.
- Added 2026-11-22: a read or star toggle now changes the screen and the pending ledger first and asks the store second; a store that refuses puts the story back. Two tests hold the store mid-write and make it fail. Unit suite 1109/1109.

Not done, with reasons:
- Bodies out of list rows: built and measured, then dropped. With each body in its own column, the 5,344-article benchmark load took 464, 463 and 505 ms against 455, 450 and 485 ms without it. Not reading bodies at all saves about 90 ms of that; the rest is decoding 5,344 rows of fields and building the lists. A cache migration is not worth that. The patch is not kept.
- Fonts installed once per web view: the shell is reloaded per story so images are requested with the story's own address as referrer; a reload drops installed fonts.
- `cleanupReadBodies` filter on `body_pruned = 0`: a row can be flagged pruned and still hold a body, so the filter would stop pruning those.
- Web list rows from server metadata: default views already get rows and bodies in one request; only folder, search and filter views would gain, and hero images are not stored for RSS items, so rows would shift when bodies arrive.
- Web cached list on load: the sign-in token is per tab, so only an in-tab reload would benefit.

---

# iOS folders sort By Feed by default (started 2026-11-17)

Branch `claude/folder-by-feed-ios`, worktree `~/code/pigeon-folder-by-feed-ios`. The web half is built separately with the same rules.

- [x] Tests first: comparator, availability, folder default, restoration of saved orders, header projection
- [x] `ArticleSortOrder.byFeed`: folders only, their default; feeds by sidebar title (case-insensitive), then feed id, then newest
- [x] Feed directory from navigation, so `feed/N` (stream) and plain keys (sync) of one feed group together
- [x] Model, cached snapshot preparation and kept-article reinsertion use it
- [x] Section label per feed in the Classic list and Front Page; headers are not articles
- [x] Unit tests green; screenshot a folder on `Pigeon Claude`

## Review
- 17 new unit tests plus `testFolderListsStoriesByFeedByDefault` (UI); full unit suite 1033/1033 green.
- Screenshot of the Design fixture folder (Classic layout) shows one label per feed. Front Page not screenshotted.
- Folder detection is by ID (`user/-/label/`), so restoration and cached preparation work before navigation loads.
- Not done: re-sorting a loaded folder when a feed is renamed; it re-sorts on its next load.


---

# Reading log: collect a month of evidence before redesigning the ranker (started 2026-11-15)

Hans reads little in the app, so the recommendations redesign waits for data.
Branch `claude/reading-log` (Worker + web), worktree `~/code/pigeon-reading-log`.
The iOS half is a separate branch, `claude/reading-log-ios`. Details: `docs/reading-log.md`.
The paused design lives on branch `claude/recommendations-v2`.

- [x] Schema v17: `reading_log` table (loosely typed, no foreign keys)
- [x] `POST /api/v1/reading-log`: validated, idempotent, skips deleted items
- [x] Web: impressions from every list (half visible for one second, once per list session, batched)
- [x] Web: open, exact reading time, scroll depth and outbound links (none were sent before)
- [x] `npm run reading-log:report` and `docs/reading-log.md`
- [ ] iOS: impressions from all three lists; exact reading time on close (branch `claude/reading-log-ios`)
- [ ] Deploy the Worker (schema bump is one-way) and release the iOS build
- [ ] Revisit around 2026-12-15: run the report; redesign once there are a few hundred shown items and 50+ reads

## Review (Worker + web)
- Verified in real Chromium against local Workers at 1280 px and 375 px: impressions equal the cards on screen,
  no duplicates, auto-selected article logs nothing, reading time exact, tab close still reports.
- That run caught one bug the fake-DOM tests could not: on a phone, reading time kept counting after going
  back to the list. Fixed and pinned by a test.
- A fresh-eyes review then found the report crediting an open to every list the article ever appeared in, and
  four ways the web client lost events (view switch and back, keyboard step past a 200-article window, logout,
  keyboard opens timed by wall clock). All fixed with tests; the report's SQL now has its own tests.
- Not done: offline queueing of log events (dropped by design), pruning of `reading_log`; `engagement_events`
  cannot tell the web app from the iOS app (only `reading_log` can).

---

# iPhone home tiles (started 2026-11-11)

Branch `claude/home-tiles`, worktree `~/code/pigeon-home-tiles`. Goal: replace the sterile list home with a tile grid (Hans: no big counts, no top pick, no Unread, no masthead; motion from the Matter notes).

- [x] `ReaderHomeTiles` projection (views minus Unread, folder headline + icons, today count) with unit tests
- [x] `ReaderHomeTilesView` + `ReaderHomeView` (tiles on compact width, list via All Feeds / Home)
- [x] Existing UI tests pinned to the list with `PIGEON_UI_TEST_HOME=list`; `PigeonHomeTilesUITests` covers the tiles
- [x] DESIGN.md and CHANGELOG
- [x] Unit tests (967), tile UI tests (4) and 7 sidebar UI tests green on `Pigeon Claude`; checked in the simulator in dark and light
- [ ] Not yet checked: real library data, feed favicons (sample data has none), iPad, accessibility text sizes, the full UI suite (CI)
- [ ] For You ideas (daily edition, reasons in words, archive lane) go to the recommendations v2 spec, not this branch

# Perf: fast folder/feed opening (started 2026-10-26)

Branch `claude/perf-navigation`, worktree `~/code/pigeon-perf`. Goal: tapping a folder or feed shows stories as fast as possible on iOS and web.

## Measured baseline (prod D1 6,712 items / 54 feeds / avg body 39 KB; iOS perf UI tests on Pigeon Claude sim)
- iOS cold feed open: 1 `stream/items/ids` + up to 5 sequential `stream/items/contents` (10 ids each) = 6 round trips; every revisit re-downloads all 50 bodies (`refreshExistingContent: true`).
- Server `stream/items/contents`: 4 sequential D1 queries per call, body serialized twice (`summary` + `content`). Render CPU 1.2 ms/item avg (58 ms per 50) — fine on Workers.
- D1 SQL: feed unread 3 ms, folder 1.5 ms, reading-list 0.4 ms, Today 11.4 ms (non-sargable strftime) vs 0.4 ms sargable, unread-count 65 ms (MAX(received_at) forces row reads through 2.8k overflow pages), contents 50 rows 34 ms.
- Web: first visit = ids then contents (20 of 50 bodies), revalidate re-downloads all 50 cached bodies; shell HTML ~400 KB rebuilt per request, no cache headers.
- iOS UI perf tests (3 iterations): folder expand/collapse 11.9 s clock / 2.41 s CPU; cached feed navigation 24.2 s / 5.54 s CPU; sidebar scroll 5.2 s / 1.02 s CPU.

## Protocol additions (first-party only; Reeder/NetNewsWire unaffected)
1. `items.content_version INTEGER NOT NULL DEFAULT 0` (schema v15). Bumped by every writer that changes `html_content`, `text_content`, or `content_pruned_at` (rss-fetcher upsert, cron prune). Read/star changes do not bump it.
2. `GET /reader/api/0/stream/items/ids`: each itemRef = `{ id, timestampUsec, read, starred, contentVersion }` (last three are Pigeon extensions; `contentVersion` is a string).
3. `stream/items/contents` and `stream/contents`: each item gains `contentVersion`. When the request has an `X-Pigeon-Client` header, emit only `content` (omit `summary`). Without it keep both.
4. Schema v15 replaces `idx_items_unread_feed` with `idx_items_unread_feed_date ON items(feed_key, received_at DESC) WHERE is_read = 0`.

## Tasks
### Server (src/greader.ts, migrations, rss-fetcher, cron-handler)
- [x] S1 schema v15: content_version column + index swap (+ SCHEMA.sql)
- [x] S2 bump content_version in rss-fetcher upsert and cron prune
- [x] S3 ids refs carry timestampUsec/read/starred/contentVersion
- [x] S4 loadResponseItems: one `batch()` (items+feeds+tags+categories), contentVersion in items, single body for X-Pigeon-Client
- [x] S5 Today `ot`: sargable `received_at >= ISO` predicate
- [x] S6 unread-count + subscription/list: one batch instead of 3 sequential queries
### Web (src/browser-app.ts, browser-app-client.ts, index.ts shell route)
- [x] W1 first visit via single `stream/contents?n=50`, X-Pigeon-Client header
- [x] W2 revalidate: apply read/star from refs, fetch only missing/changed bodies; ensureArticleContent skips cached
- [x] W3 mergeArticleIntoCache incremental; Set-based membership checks
- [x] W4 memoize shell HTML; ETag + Cache-Control on /app
### iOS
- [x] I1 Recommendation.contentVersion; thread through model merges
- [x] I2 stream ref/item models gain the new fields
- [x] I3 recommendationsPage: reuse cached bodies by version, apply read/star from refs, one contents request (≤50 ids), X-Pigeon-Client everywhere, drop refreshExistingContent
- [x] I4 tests for the new flow; fix chunk-sequencing tests
- [x] O1 OfflineLibraryStore: cached ISO8601 formatters, reader_id index, no double decode in scoped load
### Wrap-up
- [x] npm test (886 pass) + typecheck; iOS unit suite (805 pass); perf UI tests unchanged within noise (fixtures bypass the network)
- [x] CHANGELOG Unreleased, README notes
- [x] PR #140, /code-review (7 of 8 findings fixed)
- [ ] CI green, merge, deploy worker first (v15 migration), then TestFlight; verify live

## Review
- Root cause of slow folder/feed opens was the network protocol, not rendering: six sequential round trips per cold open and full body re-downloads on every revisit. Server SQL was already cheap except unread-count (65 ms, fixed by a covering index) and Today (non-sargable cutoff).
- Body versioning (`content_version`) is what lets revisits skip downloads; every body writer must bump it (rss upsert, cron prune, email original_url fill).
- Remaining ideas not done: prune `sync_changes` (74k rows, never compacted); `app/status` full item scan; iOS view-layer micro-costs (linear `item(withID:)`, per-render filters) were not measurable in the perf UI tests.



# Pigeon — Task Tracker

## Phase 1: Foundation

- [x] Initialize Wrangler project with TypeScript
- [x] Install `postal-mime` dependency
- [x] Create `wrangler.toml` with D1 binding placeholder + env vars
- [x] Write `src/types.ts` (Env interface)
- [x] Write `src/index.ts` (fetch + email handlers)
- [x] Verify `wrangler dev` starts and `/health` works
- [x] Git init + first commit
- [x] **Manual: Cloudflare setup** (see below)
- [x] **Manual: Deploy + test email** (see below)

### Manual Cloudflare Steps (you do these)

1. **Create Cloudflare account** (if needed) and add your domain — change nameservers at registrar
2. **Wait for DNS propagation** (~5-30 min, until CF shows domain as "Active")
3. **Enable Email Routing** — CF dashboard → Email → Email Routing
4. **Create D1 database:**
   ```bash
   npx wrangler d1 create pigeon-db
   ```
   Then paste the `database_id` into `wrangler.toml`
5. **Update `BASE_URL`** in `wrangler.toml` to your actual domain (e.g. `https://feeds.yourdomain.com`)
6. **Deploy:**
   ```bash
   npm run deploy
   ```
7. **Link email routing to Worker** — CF dashboard → Email Routing → route `rss@yourdomain.com` to the `pigeon` worker
8. **Test** — send an email to `rss@yourdomain.com`, then:
   ```bash
   npm run tail
   ```
   You should see the log line: `Email received | from=... to=... size=... bytes`

## Phase 2: Parse + Store
_Complete_

## Phase 3: RSS Serving
_Complete_

## Phase 4: Google Reader API (Reeder Classic)

- [x] Add `is_read` and `is_starred` columns to items table (schema migration)
- [x] Add `idx_items_unread` index
- [x] Add `API_PASSWORD` to Env interface
- [x] Create `src/greader.ts` — Google Reader API handler
  - [x] Auth: ClientLogin, token generation, auth validation
  - [x] GET /reader/api/0/token
  - [x] GET /reader/api/0/user-info
  - [x] GET /reader/api/0/tag/list
  - [x] GET /reader/api/0/subscription/list
  - [x] GET /reader/api/0/unread-count
  - [x] GET /reader/api/0/stream/items/ids
  - [x] POST /reader/api/0/stream/items/contents
  - [x] POST /reader/api/0/edit-tag
  - [x] POST /reader/api/0/mark-all-as-read
  - [x] ID conversion utilities (parseItemId, toGoogleItemId, isoToUnix)
- [x] Update `src/index.ts` with greader routes
- [x] Update `wrangler.toml` with dev API_PASSWORD
- [x] Update SCHEMA.sql with new columns + index
- [x] `npx tsc --noEmit` — clean
- [ ] **Manual: Run schema migration on remote D1**
- [ ] **Manual: `wrangler secret put API_PASSWORD`**
- [ ] **Manual: Deploy + test with curl**
- [ ] **Manual: Add to Reeder Classic as FreshRSS**

### Deploy Steps

1. Run schema migration:
   ```bash
   wrangler d1 execute pigeon-db --remote --command "ALTER TABLE items ADD COLUMN is_read INTEGER DEFAULT 0;"
   wrangler d1 execute pigeon-db --remote --command "ALTER TABLE items ADD COLUMN is_starred INTEGER DEFAULT 0;"
   wrangler d1 execute pigeon-db --remote --command "CREATE INDEX idx_items_unread ON items(is_read, feed_key);"
   ```
2. Set production password:
   ```bash
   wrangler secret put API_PASSWORD
   ```
3. Deploy:
   ```bash
   npm run deploy
   ```
4. Test:
   ```bash
   curl -X POST 'https://pigeon.hans-cho.workers.dev/accounts/ClientLogin' -d 'Email=pigeon&Passwd=YOUR_PASSWORD'
   ```
5. Add to Reeder Classic as FreshRSS → URL: `https://pigeon.hans-cho.workers.dev`, username: `pigeon`, password: YOUR_PASSWORD

## Folder mark-as-read feed badges — September 13, 2026

- [x] Inspect released main and preserve the unrelated primary checkout.
- [x] Reproduce stale child-feed badges in native and iPad UI tests.
- [x] Fix folder read propagation and add a failing-before/passing-after regression.
- [x] Verify native tests, folder UI behavior, and clean Release build (496 native tests and two iPad UI tests passed).

Release, tester availability, and simulator cleanup are tracked in the associated PR, Actions runs, and task verification record.

## iOS: Front Page layout (switchable with Classic)

Goal: add the "Front Page" newspaper layout (direction A) for the iPhone story list, with a one-tap switch back to the current list ("Classic") so both can be lived with side by side. Classic stays exactly as it is today.

### Design
- New `ReaderHomeLayout` enum (`classic`, `frontPage`) persisted in `ReaderTypographySettings` next to `timelineDensity` (key `pigeon.reader.home-layout.v1`, default `classic`).
- Switch lives in two places:
  - Toolbar `Display` menu (`ArticleListToolbar.swift:59`): a "Layout" picker above Timeline density, so flipping takes two taps from any list.
  - Settings → Reading: a "Layout" picker next to "Timeline".
- Timeline density applies to Classic only; the density picker is hidden while Front Page is active.
- Swap point: `ArticleListView.swift:130`. Only the `List { ForEach … ArticleRowView }` branch changes. Empty, search, error and loading states, `.refreshable`, pagination (`loadMoreControls`), thumbnail prefetch and `model.select(article:)` are all reused unchanged.
- Front Page applies on compact width (iPhone) only. iPad regular width keeps Classic for now.
- Reader screen, sidebar and settings are untouched in this pass.

### Front Page view (`Features/Reader/FrontPageView.swift`)
- Masthead: the collection title in an italic serif (Bookerly, falling back to New York), the date, and an "N unread" line.
- Lead story: the first story of each page, in the collection's existing order (For You is already ranked by score). Changed from "best story with a thumbnail": picking by read state or image would reshuffle the page after reading, and checking HTML for images on every render is too slow. Shown as a full-width image, a coloured small-caps sender kicker, a large serif headline and a 2-line deck taken from `text`.
- Below that, a two-column headline grid: kicker plus serif headline, with a small thumbnail when one exists.
- The page lays out in "pages" of about 13 stories each (1 lead plus a grid of 12), separated by a rule. Pagination keeps using the existing load-more trigger at the bottom.
- Read stories fade to about 50% but stay in place. No unread dots and no swipe actions.
- The long-press context menu has the same actions as Classic: read/unread, star, mark above/below.
- Sender kicker colour is a stable hue hashed from `feedKey`, from a small fixed palette tuned for contrast in light and dark.
- Accessibility: each story is one element labelled with sender, headline and read state. Dynamic Type is supported, and the grid collapses to one column at accessibility sizes.

### Steps
- [x] 1. Add `ReaderHomeLayout` and its persisted property, with unit tests for the default, round-trip and unknown raw value.
- [x] 2. Add the Layout picker to the Display menu and to Settings → Reading; hide density while on Front Page.
- [x] 3. Build `FrontPageView`: masthead, lead story, grid, read fade, context menu.
- [x] 4. Add a pure, unit-tested `FrontPageLayout` helper that picks the lead story and chunks pages, plus kicker colour hashing.
- [x] 5. Wire the swap in `ArticleListView` with compact width plus `frontPage`.
- [x] 6. Highlight the selected Front Page story with `Color.accentColor.opacity(0.1)`. Scroll restoration is explicitly out of scope; Front Page does not use `ReaderListViewportController`.
- [x] 7. Add UI tests: toggle the layout from the Display menu, open a story from Front Page, toggle back, and confirm Classic is unchanged.
- [ ] 8. Verify in the simulator: both layouts with real feeds, plus For You, Today, an empty feed, search, a dark theme, the largest Dynamic Type size, and flipping the layout 5+ times rapidly.

### Out of scope (later, if Front Page wins)
- A tab bar or NavigationStack restructure, the reader pill, the Aa sheet, design tokens.
- Front Page on iPad.

### Review
Merged to `main` in PR #137 (`b46ae87`) on 2026-10-25. Not yet on TestFlight.
- New: `FrontPageLayout.swift` (page chunking, deck text, image filter, stable kicker colour hash) and `FrontPageView.swift`. The setting is `ReaderHomeLayout` in `ReaderTypographySettings`. Pickers are in Display menu → Layout and in Settings → Reading → Layout.
- Classic is unchanged. Front Page reuses the list's selection, context-menu actions, pull to refresh, automatic and manual load-more, the "new stories" button and thumbnail prefetch.
- Images use the shared thumbnail pipeline, so they load only under the "Load Normally" image policy. Logos, spacers and banner-shaped images are skipped.
- Verified:
  - Debug build with zero first-party warnings (CI gate script).
  - New unit tests pass (layout, deck, image filter, palette, setting persistence).
  - The new UI test (switch to Front Page → open story → back → switch to Classic) passed 3 of 3 runs.
  - Full suite, 797 unit tests plus the UI tests: 5 failures under load (a bulk-undo timing test, a hitch performance test, three Personalization UI tests that lost the app). All 5 pass when re-run in isolation.
  - Simulator screenshots checked in light, dark, XXXL and AX5 text sizes. The AX5 dateline wrapping was fixed.
- Not verified: real account feeds, Today, an empty feed, search on Front Page, rapid repeated layout flips, iPad (where Front Page is intentionally off).
- Follow-up in the same PR: the bulk read/undo timing test flaked because undo took ~1.9s against a 2s budget. Pending-status overlay matching now uses a direct alias lookup, and `ReaderArticleIdentity.matches` compares ids without building Sets. Undo now takes ~1.3s and bulk read ~0.89s. The remaining cost is about 1,800 per-article SQLite upserts in `persistCollections`.

# Keep read stories in Unread lists (2026-11-02)

Branch `claude/sticky-read`, worktree `~/code/pigeon-sticky-read`. Opening a story in an Unread-filtered list made its row vanish at once.

- [x] Research other readers (NetNewsWire, Unread, NewsBlur, FreshRSS, Miniflux, Gmail): snapshot list re-filtered on deliberate events is the common fix.
- [x] iOS: `ReaderKeptArticles` keeps rows that left the read filter; reset on collection switch, filter/sort change, pull-to-refresh, bulk mark read, account change, 15 min away.
- [x] Web: `keptItemIds` for the active view's query; same reset events (view switch, query change, refresh button, bulk mark).
- [x] Tests first on both clients; `npm run check` green, `PigeonReaderTests` 833/833.

## Review
- Unstarring in Starred still removes the row immediately (out of scope).
- Not exercised on a device yet; unit tests only.

# For You ranking audit follow-up (2026-12-11)

- [x] Clean URL and template terms and discount common matches.
- [x] Exclude self-matches while retaining direct feedback.
- [x] Learn from capped, meaningful reads.
- [x] Remove publisher affinity and its explanations.
- [x] Reset saved-link learning without removing saved items.
- [x] Cover quiet feeds within the existing ranking budget.
- [x] Compare rankings using historical impressions and subsequent reading.

Review. Reproduced all five initial regressions before the fix. Checked the ranking and reset against SQLite, compared recommendations on read-only production data and ran historical replay. The small For You sample cannot establish an improvement in readership.

# For You discovery (2026-12-12)

- [x] Age individual stories by shelf life and match digest sections independently.
- [x] Match separate interests with local semantic vectors and explicit feedback.
- [x] Group duplicate coverage before paging and surface other versions.
- [x] Label stable discovery picks and add scoped feedback on web and iOS.
- [x] Verify Worker, replay, web controls and iOS locally.

Review note. Checked the same ranking with and without bodies, persisted page order across restart, feedback scope and undo, and the five-run discovery tests. The existing recommendations Durable Object keeps headline vectors local. No schema change or external model is required. Review caught flattened RSS sections, feed aliases in iOS, metadata-only web rows and asymmetric tracking links. Fixed all four. The Worker suite passed with 1,397 tests, the dedicated simulator passed 1,208 unit tests and the local web check covered 39 pages plus three feedback menu screenshots. Read-only historical replay had one meaningful read across six For You sessions, too little to claim an improvement.

# Reader features — schema v20 (2026-12-19)

- [x] Add storage for Daily Edition, What's Changed Since I Read This, Best Links Across Subscriptions and Follow Unfolding Stories.
- [x] Verify fresh installs and v19 upgrades, including repeat startup and unchanged sync triggers.

Review note. The v19 upgrade preserves existing tables, triggers and sync events. Fresh and upgraded schemas match. Five migration runs covered concurrent startup, rollback and retry. `npm run check` passed with two opt-in browser tests skipped and two moderate audit findings.
