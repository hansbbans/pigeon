# Web: For You count in the sidebar (2026-12-16)

## Why

Hans reads the web app in Ardia. Today shows its unread number in the sidebar; For You shows none, so it is not clear whether For You has anything new. The iPhone app already shows a For You number. The web sidebar leaves it out on purpose (For You, Starred and Recently read had no count).

## What

- For You shows a number in the web sidebar: the unread stories in its ranked pool, the same rule as iOS (`ReaderAppModel`, `forYouCount`).
- Stories hidden from For You in this page (not interested, hide story, already known, muted source) do not count.
- No number until the pool is known (blank, not "0").
- Unchanged: Starred and Recently read stay without numbers; the Cards Home tiles and Front Page mastheads keep their current counts.

## How (approved approach)

- The pool comes from For You's own list whenever it loads, or, so the number shows without opening For You, from one body-less request (`/api/v1/recommendations?view=for-you&content=none`) after the sidebar and first list load, delayed a few seconds.
- Read state follows local changes (`applyArticleState`: single, bulk and passed-over reads, undo) and server read flags from list refreshes (`applyItemRefStates`), so reading a story anywhere updates the number at once.
- The background request repeats only when the pool is older than 15 minutes and the tab becomes visible again, or after the For You topics change or a source is muted. Opening For You always refreshes the pool. Never while reading offline, while the browser is offline, or while the tab is hidden; after a failed background request, not again for a minute.
- An answer that left before a local read change cannot undo it, whether or not the page holds a copy of the story: read changes are versioned per story while a pool load is out (and for pool stories always). Only the newest load's answer is kept, and none from before a topic change.
- Approaches considered: (1) recompute on every unread-count refresh: one ranking request per sidebar refresh, too costly on the recommendations Worker; (2) count only after For You has been opened: no number until then, which misses the point; (3) chosen: background pool plus local updates.

## Left to the builder

- Exact delay of the background request (a few seconds) and where the pool state lives in `browser-app.ts`.
