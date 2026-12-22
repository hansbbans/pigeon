# Pigeon

Pigeon is a Cloudflare Worker turning newsletters and RSS into Atom feeds and a Google Reader-style API, plus the `PigeonReader` iOS app in `ios/PigeonReader`. Overview & deploy: `README.md`. CI rules: `docs/ci-validation.md`. Design system (iOS & web): `DESIGN.md`. Release: `docs/testflight-release.md`. Numbered `0x-*/` folders are original design docs, not current state.

## Worker
- **Checks:** `npm run check` (tests, typecheck, audit); `npm test` for a fast loop.
- **Deploy:** `npm run deploy` (ships `pigeon-recommendations`, then `pigeon`). CI never deploys, so prod drifts behind `main`. Before deploying: compare `npx wrangler deployments list` with `main`, and check live schema via `npx wrangler d1 execute pigeon-db --remote --command "SELECT value FROM _meta WHERE key='schema_version'"`. Schema bumps are one-way (keep out of hotfixes). Afterward verify `https://pigeon.hanscho.com/health` and report the deployed commit. (No D1 restore point before deploys; Hans declined.)
- **Invariants:** ISO 8601 UTC dates; Atom entries wrap HTML in CDATA; email handler catches and logs instead of rethrowing (rethrows trigger Cloudflare retries); cap D1 rows below 1 MB (`MAX_CONTENT_SIZE` in `src/email-handler.ts`); dedupe via `INSERT OR IGNORE` on `message_id` UNIQUE index; test email handler with saved `.eml` fixtures (cannot run locally).
- **Conventions:** TypeScript strict, ESM only. `src/` uses Web APIs only (no `fs`, `Buffer`, `require()`, or `node:` imports even with `nodejs_compat`); Node is fine in `scripts/`. Use `postal-mime` (not `mailparser`), hand-rolled Atom in `src/feed.ts`, `fast-xml-parser` on input only (`src/rss-parser.ts`), `crypto.randomUUID()`, `DB.batch()` for multi-statement D1 writes, and `normalizeFeedKey` (`src/normalize.ts`) for feed keys.
- **Sync & log rules:** Writers to `items` must avoid no-op updates (bloat `sync_changes`). Never delete `sync_changes` rows (web push relies on each article's first event). Reading log: `docs/reading-log.md`; `npm run reading-log:report`.

## iOS
- Run `xcodegen generate` in `ios/PigeonReader` after adding or removing files.
- **Tests:** Boot `Pigeon Claude` first, then:
  `xcodebuild test -project ios/PigeonReader/PigeonReader.xcodeproj -scheme PigeonReader -destination 'platform=iOS Simulator,name=Pigeon Claude' -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO`
- **Fast local loop:** Add `-only-testing:PigeonReaderTests` plus `-only-testing:PigeonReaderUITests/<Class>` for only touched UI classes. The full UI suite (~28 min) is CI's job (nightly, `ui_suite=full`, or release).
- Keep `.github/ios-smoke-ui-tests.txt` in sync if renaming or removing any listed smoke test.
- **Design rule:** The reader must not look like Mail (no sender/subject/preview rows, no swipe-to-triage as main interaction, no unread dots as organizing idea—lean editorial/magazine). Before proposing a redesign, ask what Hans dislikes about the current screen.

## Cross-platform & web UI
- Worker/web-only PRs (`src/`, `test/`, `migrations/`, npm manifests) and `extension/` skip the Mac iOS job, so web and iOS work can run in parallel worktrees. Build cross-platform features in order: API → web → iOS. Keep API backward-compatible with the current TestFlight build.
- Batch `.github/` edits into one PR (any `.github/` change runs the native iOS job).
- After web UI changes, run `npm run visual:check` locally (screenshots `/` login/reader/settings/library at 375/768/1280 px into gitignored `visual-check/`; fails on console errors or non-2xx; `-- --base-url <url>` checks a live server with `PIGEON_API_PASSWORD`).

## CI, merging & release
- **CI:** PRs and pushes to `main` run iOS unit tests + smoke UI tests (full UI runs nightly at 08:00 UTC or via `gh workflow run ci.yml --ref main -f ui_suite=full`). Dual-lane Xcode Cloud support is wired (`local` as of 2026-12-19; **not ready** for `cloud` until a smoke-only scheme/test plan replaces the 104-test full suite). See `docs/ci-validation.md` and `~/agent-kit/docs/ios-ci-lanes.md`.
- **Merge gate:** Requires `CI required validation` **plus** the `Workstream reviewed head` commit status on the exact head SHA (post only after reviewing the PR and fixing findings):
  `gh api repos/hansbbans/pigeon/statuses/<sha> -f state=success -f context="Workstream reviewed head" -f description="Reviewed by agent: <one-line summary>"`
- **Release / TestFlight:** Add `## [<version>] - <date>` in `CHANGELOG.md` and sync `VERSION` in a PR (`MARKETING_VERSION` lives in `ios/PigeonReader/project.yml`). Then from clean `main`, run:
  `node scripts/release-new-build-to-testflight.mjs --monitor-state /tmp/pigeon-release-request.json --monitor-receipt /tmp/pigeon-release-receipt.json`
  Resume interrupted waits with `--resume-monitor` on the same state file; never dispatch twice.
