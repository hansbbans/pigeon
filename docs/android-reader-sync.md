# Pigeon on Android and shared reader state

Open a story on the phone, continue on a Boox without a connection, then pick
it up on the web. The same Pigeon login owns the library on all three. A
device can still read its cache when the network or the new endpoint is down.

## What already works

The audit used `main` at `3c9d1f3`. The Worker serves one account per
installation. The native clients use ClientLogin. The browser uses its web
session. Both already authenticate to `/api/v1`.

| State | Existing path | Android |
| --- | --- | --- |
| Library and bodies | `GET /library` pins a snapshot cursor. `POST /library/articles` hydrates metadata. `GET /sync` delivers feed, article and status changes, including deletes. | Save each page and its continuation together, then follow the pinned cursor. Fetch a chosen body first and cache recent stories for offline use. |
| Read and starred | Google Reader edits and `POST /mutations` converge on the same item status. iOS and web already queue offline edits. | Send absolute `set_read` and `set_starred` values with stable mutation IDs. Preserve the existing server commit order. Overlay pending edits until acknowledged. |
| Read It Later | `POST /saved` deduplicates URLs. A save is a separate item in `pigeon:saved`. Reading archives it. `remove_saved` deletes only that copy. | Keep stars separate. List active and archived saves, queue saves and removals, and use the existing body and deletion paths. Pending links can receive extracted text from the other clients. |

The last two pieces are local today. In iOS, `ReaderAppModel` restores
fractional article offsets from the offline library and
`ReaderTypographySettings` uses UserDefaults. In `src/browser-app.ts` the
browser restores account-scoped fractions from localStorage, also stores
positions in IndexedDB, and uses local preferences. The reading log and
quarter-depth engagement events cannot restore an exact place.

## Small, independent sync contract

Add authenticated `POST /api/v1/reader-state`. A request contains a numeric
`cursor` (initially 0) and up to 32 edits with `key`, `value` and the last
observed `baseRevision` for that key (0 for a new key). An empty edit list
pulls changes. Return `current` rows for submitted keys, `missing` keys
for deleted items, up to 200 ordered `changes`, the page's next `cursor` and
`hasMore`. Rows carry `key`, `value` and `revision`. A `current` revision may
be ahead of the page. Advance only to the page cursor after applying it
locally. A missing article cannot be recreated by an old edit.

* `position:<item UUID>` holds 0 through 1, the fraction of scrollable travel
  or page index divided by last page index. Use the stored item ID, including
  on Google Reader content responses to Pigeon clients. Row numbers can be
  reused. Restore once on open. Record user movement, including moving
  backwards. Ignore layout, automatic restoration and pages that fit.
* Share individual reading choices for theme, typeface, size (18 at 1×),
  line spacing, margins, column width, automatic read policy and reading
  time labels. Apply supported values within each device's range. Keep a
  local choice when a face or theme is unavailable. Device appearance,
  e-ink, image privacy, shortcuts, notifications, list layout, extraction
  modes, credentials and integration tokens stay local.
* Preserve existing local values until a shared value exists. Only explicit
  changes publish settings. Installing or reconnecting sends no defaults.
  Applying a remote change must never queue an edit or move an open page.

The JSON settings are `theme` (app, system, light, dark, dark-gray or
sepia), `font` (geist, allo, bookerly, serif, sans or system), `fontSize`
(14–28), `lineHeight` (1.2–2.2), `margins` (0–64), `width` (480–960),
`markRead` (manual, opened or progress at 60%) and `showReadingTime`
(boolean). Read It Later keeps its existing end-of-story archive behavior.

Use one additive D1 table with a unique key per account and an increasing
server revision. Keep one current value per key, separate from article
triggers, `sync_changes` and its cursors. Provision the table on the first
authenticated request so a rollback can still use schema v20. Validate
types and bounds. Apply
the batch atomically. A write succeeds only against its observed revision.
If two devices edit the same key offline, the first committed change wins
and the other receives that value. This permits deliberate rereads, avoids
device-clock ordering and makes a lost-response retry safe. Unrelated keys
merge independently.

Persist a coalesced queue per account, including the last submitted
snapshot. Replay that snapshot after a lost reply to recover its revision.
Acknowledge only the submitted version of a local edit. If the user edited again during the request, keep
the newer intent for the next batch. Retry on reconnect, resume and refresh.
An older Worker returning 404 leaves the local queue intact and does not
block existing library sync. Skip late responses after sign-out.

## Android reader

Use Kotlin, Jetpack Compose, local SQLite transactions and WorkManager for
network-constrained retries. Keep the login token under Android Keystore
protection. Parse feed HTML into native reading text and safe links without
executing scripts or fetching tracking images. This means maintaining a
second native UI and giving up some newsletter formatting. In return the
reader controls line breaks, hardware keys and offline storage directly.
A WebView wrapper would reuse more CSS but would couple pagination to the
web page's layout and loading lifecycle.

Default to e-ink on the Boox Go Color 7 (Android 12, 1264 × 1680 at 300 ppi).
Use black on white, generous type, static page changes and full lines.
Volume down advances and volume up goes back while reading. Keep on-screen
controls and an optional scrolling mode. E-ink overrides the displayed
palette without changing the account theme.

## Rollout and checks

Ship the optional endpoint before relying on it in web, iOS or Android.
Exercise old clients, stale edits, retries, deletion, account changes and
offline restart. Check a long story across different page sizes, both save
types and an explicit unread reversal. Verify Android 12 with the debug APK.
Hans should confirm the physical Boox keys and screen refresh, and check
position restoration and settings on an iPhone before release.
