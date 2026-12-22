# CI validation

Every main push and pull request runs CI; no workflow-level path filters hide the required check. CI also runs nightly on `main` and on demand through `workflow_dispatch`. `CI required validation` always reports whether all selected validation succeeded. A failed, cancelled, unexpectedly skipped, or missing selected job fails that check.

CI classifies the complete pull request change range from its merge base, or the complete main push range. Deleted paths and both sides of renames participate. Unavailable history, empty diffs, and scheduled runs select full validation.

Native validation runs for app code, project/build configuration, dependencies, workflow changes, CI helpers, and every unrecognized path. Only explicitly known Markdown documentation and enumerated release helpers/tests can skip native validation. Pigeon's recognized backend TypeScript tests/code, fixtures, and SQL migrations run Worker checks without native validation, except the fixtures the iOS unit tests also bundle (`test/fixtures/api-contract/` and the transcript parser vectors in `test/fixtures/transcript/`), which run both. So does everything under `extension/` (the browser extension, its own npm package): the Worker job also runs `npm ci` and `npm run check` there, which tests, typechecks, builds and audits it. The Safari container app in `extension/safari/` is Swift, so it also gets its own **Safari container app build** job: `npm run build:safari` (xcodegen, then an ad-hoc signed macOS build) on the self-hosted `pigeon-ci` Mac, behind the shared iOS runner lock (GitHub-hosted macOS runners went unassigned for 15 minutes on several nightlies, which cancelled the job and failed the required gate). The job runs only when `extension/safari/`, `extension/scripts/build-safari.sh` or `.github/` changes, and on full (scheduled or dispatched) runs; `safari_scope()` in `ci_scope.py` decides, and the required gate checks it like the other suites. Mixed changes select every necessary suite. Tooling fixtures always run on Linux.

The allowlists and fail-closed gate are in `.github/scripts/ci_scope.py`; fixture tests are in `.github/scripts/test_ci_scope.py`. A new path needs an explicit policy decision before it can skip native validation. Native jobs preserve existing self-hosted runner and simulator cleanup behavior. Fork changes that need the native or Safari job cannot run on the trusted self-hosted runner and fail the required gate rather than claim proof.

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

A TestFlight release checks CI evidence inside its upload job on the self-hosted Mac runner. That runner also runs CI's iOS job, so the workflow never waits for an in-progress CI run; `scripts/release-new-build-to-testflight.mjs` waits for `main`'s exact-commit CI to finish before it dispatches. External releases (`internal_only: false`) require a green exact-SHA `main` run (push, schedule, or dispatch) whose `Run unit and full UI tests` and `Clean Release build` steps succeeded. Internal-only releases (`internal_only: true`, the default) also accept a green exact-SHA `main` run whose `Run unit and smoke UI tests` and `Clean Release build` steps succeeded. Either way every job in the run must succeed (Worker, tooling, scope, gate, and native), except that two jobs may be skipped: the Safari container app build, which push runs skip, and `Xcode Cloud result`, which only pull requests use. A non-green run newer than the qualifying run forces release tests.

## Xcode Cloud lane

Shared dual-lane rules (`ci_lane.py`, repository variables, fallback behavior, and merge commands): `~/agent-kit/docs/ios-ci-lanes.md`.

With `IOS_CI_LANE` set to `cloud`, a pull request's `Xcode Cloud result` job waits for Xcode Cloud's verdict on the head commit. A pass skips the iOS job, no verdict runs it on the Mac in the same run, and a failure fails CI. Worker and Safari jobs are unchanged across lanes. With `IOS_CI_LANE` unset (the state today), every run uses the Mac and `Xcode Cloud result` is skipped. Pushes to `main`, nightly and dispatched runs, re-runs, and releases always use the Mac, so release evidence never comes from Xcode Cloud.

- **Wait runner:** Leave `IOS_CI_WAIT_RUNNER` unset here—this repo is public (GitHub's `ubuntu-latest` runner is free), whereas `pigeon-ci` would hold the sole Mac runner for up to 70 minutes.
- **Xcode Cloud workflow:** Named "PR checks", triggered on PR changes to `main` with auto-cancel on, with one Test action on the `PigeonReader` scheme (iPhone simulator) set to Required To Pass. `ios/PigeonReader/ci_scripts/ci_post_clone.sh` regenerates the project with XcodeGen; `ci_pre_xcodebuild.sh` runs display-name and signing-profile checks.
- **Parity:**
  - Unit + UI tests: Xcode Cloud Test action (currently all 104 UI tests vs. the Mac's 11 smoke tests—see "Not ready" below).
  - Project generated from `project.yml`: `ci_post_clone.sh`.
  - Display names and signing-profile mapping: `ci_pre_xcodebuild.sh`.
  - Simulator ownership guards and smoke-list existence check: `tooling` job on both lanes.
  - Smoke pass-count verification (`ios_smoke_tests.py verify-log`) and first-party warnings check (`fail-on-first-party-warnings.sh`): Mac-only (regressions caught on `main` push).
  - Full UI suite and clean Release build: `main`, nightly, and dispatched runs on Mac only.
- **Not ready / Status (2026-12-19):** Lane is `local`, no Xcode Cloud workflow exists yet (so `ci_scripts/` have never run), and an Xcode Cloud Test action cannot take `-only-testing` flags—it would run all 104 UI tests (~28 min on Mac) and burn free hours quickly. Before setting `IOS_CI_LANE=cloud`, add a smoke-only scheme or test plan matching `.github/ios-smoke-ui-tests.txt` and verify it on a real cloud build.

The required gate accepts exactly two outcomes for a selected iOS job: `Xcode Cloud result` succeeded with the verdict `pass` and the iOS job was skipped, or the iOS job succeeded (with `Xcode Cloud result` skipped on the Mac lane, or succeeded with the verdict `fallback`). A missing or unexpected lane or verdict fails the gate. The rules are in `.github/scripts/ci_lane.py` (shared unchanged with the other repositories that have the two lanes—do not edit it in this repo alone) and are called from the gate in `ci_scope.py`; fixtures are in `test_ci_lane.py` and `test_ci_scope.py`. `scripts/testflight-ci-gate.mjs` accepts a `main` run that skipped `Xcode Cloud result`.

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
