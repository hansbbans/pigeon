# Skips count against an article's topics

## Why
Pressing J past an article on its headline means "not interested". Today
that `read` event is a +0.5 boost for its source, so skipping a newsletter
makes the ranker like it more.

## Goals
- A skip lowers the topics in the skipped article's headline.
- Saving a link raises the topics of what was saved.
- Saving a link from inside an article also credits that article.
- A star stays a strong signal: stronger than any run of skips.
- A skip no longer boosts the source. Sources are not penalised either
  (rank on content, not source).

## Non-goals and anti-goals
- No new event type and no schema change. Skips and saves need no client
  change; only crediting the article a link was saved from does.
- Two PRs: Worker and web first, then the iOS link-save event.
- Reeder and other Google Reader clients must not produce skips: they send
  no opens, so every read there would look like one.
- Reads from before the web app sent opens (2026-11-16 deploy) must not
  turn into skips.
- Skips must not crowd stars and "more like this" out of the topic history.

## Approaches
- **A. Infer skips when scoring (picked).** Uses events already stored,
  covers both apps and counts skips since 2026-11-17 from the day it ships.
  Cost: pressing `m` on something read elsewhere also counts as a skip.
- B. Clients send a `skip` event. Exact, but needs a one-way schema change
  (the `engagement_events` CHECK list), web and iOS changes, a release, and
  counts only future skips.
- C. Every read without an open is a skip. Rejected: penalises Reeder reads.

## Design
- A skip is a `read` event with `client_family = 'pigeon'`, at or after
  2026-11-17T00:00Z, for an item with no `explicit_open`, `star`,
  `outbound_link`, `more_like_this`, `not_interested` or `unread` event, and
  under 10 seconds of `active_reading` in total.
- Skips are loaded by their own query with their own row limit, next to the
  existing topic-history query, and passed to `buildTopicProfile` as a
  `skip` event type.
- A `skip` weighs -1 in the topic profile (`not_interested` is -10) and uses
  headline features only, since the headline is all the reader saw. The
  existing per-item, per-feature and total clamps and the 45-day decay apply.
- `read` drops from +0.5 to 0 in source and item scoring (`src/scoring.ts`).
- Saves: every item in the Read It Later feed (`pigeon:saved`) is a `save`
  topic event dated by its `received_at` (the save time), weighing +8 like a
  star, from its title and extracted text. All saves count: from inside an
  article, the extension and the share sheet. Loaded by their own query and
  row limit. A save whose title is still the URL fallback and has no text
  yet is left out until extraction lands. Deleting a save removes its signal.
- Saving a link from inside an article (web link menu, iOS link save) also
  sends an `outbound_link` event for that article, like opening the link
  does. That credits the article's topics and source, and stops a quick
  open-then-save from looking like a skip. The iOS half ships with the next
  TestFlight build; the server needs no change for it.
- Tests first: topic profile with skips, the skip query's exclusions
  (Reeder, before the cutoff, opened, read for 10 seconds or more, marked
  unread, saved feed), that a skip no longer raises source affinity, save
  events in the profile (fallback title left out), a star outweighing many
  skips on the same topic, and the web link-save sending `outbound_link`.

## Known limits
- On iOS, paging to the next article sends an open straight away, so iOS
  skips come only from "mark read on scroll". The web's J key is the main
  source. Giving iOS the web's 3-second rule is a separate change.
- Merged to main, not deployed. Deploying changes For You during the
  reading-log experiment (planned to run to about 2026-12-16); Hans decides
  when.

## Left to the builder
The skip query's row limit, and whether -1 needs tuning once real skip
counts are visible.
