# CI validation

Every main push and pull request runs CI; no workflow-level path filters hide the required check. CI also runs nightly on `main` and on demand through `workflow_dispatch`. `CI required validation` always reports whether all selected validation succeeded. A failed, cancelled, unexpectedly skipped, or missing selected job fails that check.

CI classifies the complete pull request change range from its merge base, or the complete main push range. Deleted paths and both sides of renames participate. Unavailable history, empty diffs, and scheduled runs select full validation.

Native validation runs for app code, project/build configuration, dependencies, workflow changes, CI helpers, and every unrecognized path. Only explicitly known Markdown documentation and enumerated release helpers/tests can skip native validation. Pigeon's recognized backend TypeScript tests/code, fixtures, and SQL migrations run Worker checks without native validation, except the fixtures the iOS unit tests also bundle (`test/fixtures/api-contract/` and the transcript parser vectors in `test/fixtures/transcript/`), which run both. So does everything under `extension/` (the browser extension, its own npm package): the Worker job also runs `npm ci` and `npm run check` there, which tests, typechecks, builds and audits it. The Safari container app in `extension/safari/` is Swift, so it also gets its own **Safari container app build** job: `npm run build:safari` (xcodegen, then an ad-hoc signed macOS build) on a GitHub-hosted `macos-15` runner, free because the repo is public. It never uses the shared self-hosted Mac or its iOS runner lock. The job runs only when `extension/safari/`, `extension/scripts/build-safari.sh` or `.github/` changes, and on full (scheduled or dispatched) runs; `safari_scope()` in `ci_scope.py` decides, and the required gate checks it like the other suites. Mixed changes select every necessary suite. Tooling fixtures always run on Linux.

The allowlists and fail-closed gate are in `.github/scripts/ci_scope.py`; fixture tests are in `.github/scripts/test_ci_scope.py`. A new path needs an explicit policy decision before it can skip native validation. Native jobs preserve existing self-hosted runner and simulator cleanup behavior. Fork app changes cannot run on the trusted self-hosted runner and fail the required gate rather than claim native proof.

## Smoke, full, nightly, and release test suites

The native job always runs every iOS unit test (`PigeonReaderTests`). It runs the clean Release build, including the first-party warnings check, on every trigger except pull requests: that build is a second full compile behind the shared iOS runner lock, and it only counts toward a release on `main`, so a Release-only break or new warning shows up on `main` right after the merge. Which UI tests it runs depends on the trigger:

| Trigger | UI tests | Native step | Counts as release evidence |
| --- | --- | --- | --- |
| Pull request | Smoke list | `Run unit and smoke UI tests` | No |
| Push to `main` | Smoke list | `Run unit and smoke UI tests` | Internal-only releases (`internal_only: true`) |
| Nightly schedule (08:00 UTC, `main`) | All, including `PigeonMotionPerformanceUITests` | `Run unit and full UI tests` | Yes (internal and external) |
| `workflow_dispatch`, `ui_suite: full` (default) | All | `Run unit and full UI tests` | Yes, when run on `main` |
| `workflow_dispatch`, `ui_suite: smoke` | Smoke list | `Run unit and smoke UI tests` | Internal-only releases (`internal_only: true`) on `main` |
| TestFlight release without reusable evidence | All UI tests (internal-only releases skip `PigeonMotionPerformanceUITests` unless `force_full_tests` is set) | `Run Pigeon tests` in the release workflow | Not applicable |

The smoke list is `.github/ios-smoke-ui-tests.txt`, one `-only-testing` identifier (`PigeonReaderUITests/Class/testMethod`) per line. `.github/scripts/run-ios-tests.sh smoke` turns it into `-only-testing:PigeonReaderTests` plus one `-only-testing:` flag per entry; `DRY_RUN=1` prints the command without running it. xcodebuild silently runs nothing for an identifier that no longer exists, so two guards fail CI instead: `.github/scripts/ios_smoke_tests.py check` (in the tooling job and before the smoke run) requires every entry to name a test method in `ios/PigeonReader/PigeonReaderUITests/*.swift`, and `verify-log` after the run requires xcodebuild to report every entry as passed (a skipped smoke test fails) and a passing unit-test run with at least one test. Fixture tests are in `.github/scripts/test_ios_smoke_tests.py`. Rename or remove a smoke test and its list entry in the same change.

`ci_scope.py` writes the `ui_suite` output (`smoke` for pull requests and pushes, `full` for everything else, including unreadable events) and the required gate rejects a missing or invalid value. Scheduled and dispatched runs have no change range, so they always select full native and Worker validation. The nightly run first asks `scripts/testflight-ci-gate.mjs --full-suite-exists` whether an earlier run already proved the current `main` HEAD with the full suite; if so it skips both suites (the required gate still reports green), so the nightly only does native work when `main` changed. Unreadable evidence runs the full suite.

A TestFlight release checks CI evidence inside its upload job on the self-hosted Mac runner. That runner also runs CI's iOS job, so the workflow never waits for an in-progress CI run; `scripts/release-new-build-to-testflight.mjs` waits for `main`'s exact-commit CI to finish before it dispatches. External releases (`internal_only: false`) require a green exact-SHA `main` run (push, schedule, or dispatch) whose `Run unit and full UI tests` and `Clean Release build` steps succeeded. Internal-only releases (`internal_only: true`, the default) also accept a green exact-SHA `main` run whose `Run unit and smoke UI tests` and `Clean Release build` steps succeeded. Either way every job in the run must succeed (Worker, tooling, scope, gate, and native), except that the Safari container app build, which push runs skip, may be skipped. A non-green run newer than the qualifying run forces release tests.

## Red main

`.github/workflows/main-health.yml` watches every CI run on `main` (push, nightly, dispatch). Only runs of the current `main` HEAD count, so an older or overlapping run can't open or close it. A failure opens one `main is red` issue, labelled `main-red` and assigned to the repository owner, and later failures comment on it. The next green run closes it, except that a push run's success does not close an issue a nightly or dispatched run opened (label `main-red-full-suite`), since push runs can run fewer tests. Fix or revert before merging anything else: steps that pull requests skip only run on `main`, so this issue is how a break they would have caught gets noticed.

## iPad and other devices

CI tests on one iPhone simulator, so nothing above runs a regular-width layout. `.github/workflows/ios-device-layout.yml` (`iOS device layout`, on demand only, not a required check and not release evidence) runs `PigeonDeviceLayoutUITests`, `PigeonHomeTilesUITests` and the two iPad-only tests (`testIPadLandscapeStartupShowsSavedHomeAndRestoresStories`, `testSwitchingFeedsKeepsTheRegularSidebarStationary`) on each simulator family in its `devices` input, by default an iPhone 17 Pro, an iPad Pro 11-inch and an iPad mini, one after the other under the same shared iOS runner lock:

`gh workflow run ios-device-layout.yml --ref <branch> -f suite=layout`

`suite` is `layout`, `smoke` (adds the smoke UI list) or `full` (every UI test); `unit_tests=true` also runs the unit tests on the first device. `PigeonDeviceLayoutUITests` walks Home, the library list, a story list in Classic and Front Page, Settings, the reader, Home again from an open story, a rotation and the reading controls, in portrait and in landscape. For every screen it saves a screenshot and a text dump of element frames; both are in the run's `pigeon-device-layout-<run>` artifact, and the last step of the job prints one `PIGEON-LAYOUT-SUMMARY` line per screen (window, bars and panes with their frames) and one `PIGEON-LAYOUT-FINDING` line per observation (a control cut off by the window edge, a bar button under 30pt, bar buttons overlapping). Findings do not fail the run; a screen that does not appear does. The walk needs `PIGEON_LAYOUT_DEVICE` (the workflow passes it to the test runner) and skips without it, so CI's own suites and a release never run it. The workflow creates a simulator for a family the Mac does not have (`ios-simulator-session.py ensure`) and leaves it in place. `.github/scripts/run-ios-device-layout.sh` is the per-device runner.

The same step prints a diff when the committed `PigeonReader.xcodeproj` differs from what `xcodegen generate` produces.

## Cancellation

Superseded pull request runs are cancelled. Main and scheduled CI runs and TestFlight releases are not cancelled by that policy. The release workflows retain their separate non-cancelling concurrency groups.

Require `CI required validation` in branch protection instead of individual conditional suite checks. Repository settings are separate from this workflow change. Pigeon release reuse still requires successful exact-main scope, tooling, gate, Worker, native tests (full UI for external releases, smoke or full UI for internal-only releases), and clean Release build steps; a proportional green CI run with skipped native validation falls back to release tests.
