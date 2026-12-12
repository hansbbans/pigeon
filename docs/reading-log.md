# Reading log

Started November 2026. The recommendation ranker is being redesigned, and there
was too little reading data to judge a new one against. The reading log records
what the reader was shown and what he did with it, so the next ranker can be
compared with real behaviour. Plan: collect for about a month, then revisit
(`npm run reading-log:report` says whether there is enough).

## What is recorded

| Signal | Where | Clients |
|---|---|---|
| Impression: a card was at least half visible in a list for one continuous second, or was picked sooner. Once per card per list session. Carries the list (`view`), the 0-based `position` as displayed, a `session_id`, and for For You the ranker's `score` (both readers add `exploring: true` for a discovery pick and the web app adds `sort` when the list is re-sorted). | `reading_log` | web, iOS |
| Open: the reader chose an article. | `engagement_events` `explicit_open` | web, iOS |
| Reading time, exact to a tenth of a second, sent in 15 second chunks plus the remainder when reading stops. | `engagement_events` `active_reading` | web, iOS |
| Scroll depth, once per quarter of the article. | `engagement_events` `scroll_depth` | web, iOS |
| Link out of an article, host only. | `engagement_events` `outbound_link` | web, iOS |
| Star, read, unread, mark all read, more like this, not interested. | `engagement_events` | all clients |

`view` is one of `for-you`, `unread`, `today`, `starred`, `saved`, `all`,
`recent`, `feed`, `folder`, `search`. For `feed`, `folder` and a search inside
one, `metadata_json.stream` names the feed or folder.

A list session is one showing of one list: changing view, search, filter or
sort starts a new one, and so does coming back to the page or app after 15
minutes away. A card seen in two sessions is two impressions.

## Rules that keep the data honest

- Only an article the reader chose counts as opened. The web app selects the
  first article of a list by itself; that logs nothing. Stepping through
  articles with the keyboard counts as an open after three seconds on one.
- Reading time counts only while the article is on screen and the page or app
  is in the foreground. On the web it also stops after two minutes without a
  scroll, key press or click, so a tab left open does not look like a long
  read. A video is watched without input, so it gets 30 minutes instead (the
  player cannot tell Pigeon whether it is paused).
- Restoring a saved reading position is not scrolling: scroll depth is
  reported only once the reader moves from there.
- The article the reader opened stays "the opened article" while another one
  is showing, so switching lists and coming back keeps counting.
- A hidden page or backgrounded app logs no impressions.
- Logging never reaches the UI: sends are fire-and-forget and a failure is
  dropped. Nothing is queued offline.
- No IP address, user agent or device identifier is stored. `reading_log`
  keeps the two Pigeon apps apart as `pigeon_web` and `pigeon_ios`;
  `engagement_events` can only say `pigeon` for both.

Skips: under Mark read "When opened", the web app's automatic read of a story
the reader moved to (j, k, a click, a window step; not the list's own pick)
lists that story in `pigeon_opened` on `/reader/api/0/edit-tag`, and the read
is stored with `metadata_json` `{"autoRead":"reader_opened"}`. The ranker
counts such a read as a skip when the story has no open, star, link, "more like
this", "not interested" or unread and under ten seconds of reading, and lowers
the headline's topics (`skip` in `src/topic-matching.ts`). Manual and bulk
marks, reads queued offline and other clients never carry the tag. Saving a
link from inside an article on the web logs an `outbound_link` for that
article once the save succeeds.

The web app sent no open, reading-time, scroll or link events before this. The
live ranker reads `engagement_events`, so reading on the web now counts toward
recommendations the same way reading on iOS does.

## API

`POST /api/v1/reading-log` with `{ "events": [...] }`, 1 to 200 events, same
authentication as the rest of `/api/v1`. Each event: `itemId` and `type`
(`impression`) are required; `view` is required for impressions; `id`,
`position`, `value`, `sessionId`, `occurredAt` and a small `metadata` object
are optional. Idempotent per `id`. Events for items that no longer exist are
skipped and counted in `skipped`; a malformed event is dropped by itself and
counted in `rejected` (the clients send once, so one bad event must not cost
its batch). A batch with no valid event is a 400. Validation lives in
`src/reading-log.ts`;
`event_type` has no CHECK constraint, so a new kind of event needs no schema
change.

## Reading the data

`npm run reading-log:report` (add `-- --days 7`) prints whether each app is
still logging, weekly totals, shown versus opened per list, and whether higher
For You positions are opened more. A separate row counts labeled discovery impressions, opens and reads in server order. Older clients do not send this marker. It only reads.

An open is credited to the impression it came from: the latest impression of
that article from an hour before the open to ten seconds after it. So an
article opened from Unread and later shown in For You counts for Unread only.
Opens with no impression on record (Reeder, or a build without logging) are
counted separately. Opens do not say which app they came from, so an article
shown on the web and opened on the phone within the hour is credited to the
web list.

The For You position table leaves out impressions from a re-sorted list, where
position is not the ranker's order.

Known limits on iOS, small enough to leave: a list under a sheet (Settings,
say) still counts as on screen; each change of the search text is a new list
session, so slow typing logs the same results again; and a For You score is
the one current when the impression is sent, which after a refresh can be
newer than the ranking on screen.

`reading_log` has no foreign keys, so the history survives a deleted article.
Nothing prunes it yet: at a few hundred impressions a day it grows by roughly
2 MB a month against the 500 MB D1 cap. Add pruning before leaving it on for
more than a year.

## Comparing rankings

Run `npm run ranking:compare -- --remote` for the last 30 days. Add
`--days 7` to shorten the window or `--view for-you` to isolate one list.
Omit `--remote` to use local D1. This reads impressions, events, article
metadata and bounded excerpts. Only SELECT statements reach D1. Replay
uses SQLite in memory and prints aggregate counts.

Each session starts from the same distinct articles. The Worker groups qualifying duplicates and may suppress known links, so `ranked` can have fewer entries than the two baselines.
`displayed` uses the logged positions, including any manual sorting.
`recency` puts the newest first. `ranked` uses the current Worker scorer,
with history strictly before the first impression in the session. It
reconstructs stars from events and uses saves dated before the session.
The latest reset limits how far back replay can go. It never imports
today's monitored topics or current starred flags as past preferences.

A meaningful read is 15 seconds of active reading accumulated after
the impression and before the next impression of that story or one hour,
whichever comes first. A positive explicit response is a star or More Like
This in the same window. `firstPicks` counts meaningful reads at rank one.
`readsAt10` and `starsAt10` count both kinds of success separately in the
first ten positions. `starsBelow20` counts explicit positives outside the
first twenty. These metrics compare order before applying the cutoff.
`qualified` and `readsAboveCutoff` show how many candidates and meaningful
reads clear the actual score threshold. `missing` counts unavailable
articles or arrivals after the session began.

This is a diagnostic on previously shown stories. It cannot recover unseen
alternatives, exact past article revisions, extraction times, past sort
preferences or the full candidate pool used for term frequencies. Replay
loads up to 180 days of earlier history. It omits saved lists, rejected
stories and rows without a session or position. A short list can put every
story in the top ten. Use a prospective comparison before claiming a lift.
