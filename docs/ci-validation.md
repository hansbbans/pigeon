# CI validation

Every main push and pull request runs CI; no workflow-level path filters hide the required check. CI also runs nightly on `main` and on demand through `workflow_dispatch`. `CI required validation` always reports whether all selected validation succeeded. A failed, cancelled, unexpectedly skipped, or missing selected job fails that check.

CI classifies the complete pull request change range from its merge base, or the complete main push range. Deleted paths and both sides of renames participate. Unavailable history, empty diffs, and scheduled runs select full validation.

The Linux tooling job always runs. The classifier combines the jobs for all changed paths. Independent product jobs start together after classification.

| Change | Product checks |
| --- | --- |
| Recognized Markdown in docs, tasks and project guides, or listed release helpers | Tooling only |
| Worker TypeScript, private fixtures, migrations, root npm manifests, TypeScript or Wrangler config | Worker |
| Android sources, build files and wrapper | Android unit tests, lint, debug APK and device test compilation |
| Browser extension | Extension tests, types, builds and audit |
| Safari container or its build script | Extension plus the Safari container build |
| iOS or unrecognized paths | iOS, Worker and extension |
| Shared reader or transcript fixtures | iOS, Worker and extension |
| API contract fixtures or shared iOS fonts | iOS, Worker, extension and Android |
| Main CI workflow, scope classifier or full validation | All jobs |

Both npm jobs use their own lockfile cache. Android uses a Gradle cache keyed by build scripts, properties and wrapper settings. The Android job now runs inside CI so a selected failure blocks the required check, including on large diffs. Safari runs on the self-hosted Mac under the shared lock with a separate owner. Changes to CI infrastructure under `.github/` also select Safari, except the former standalone Android workflow. Forks cannot run either Mac job, so a required Mac build on a fork fails the gate.

The product checks in `.github/scripts/ci_scope.py` and the shared iOS gate must both pass. Run the combined fixtures with `PYTHONPATH=/path/to/ios-ci/scripts python3 .github/scripts/test_ci_scope.py` using the shared v1 checkout. The fixtures also find a checkout next to Pigeon.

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

`ci_scope.py` writes the `ui_suite` output (`smoke` for pull requests and pushes, `full` for everything else, including unreadable events) and the required gate rejects a missing or invalid value. Scheduled and dispatched runs start with all product jobs selected. The nightly run first asks `scripts/testflight-ci-gate.mjs --full-suite-exists` whether an earlier run already proved the current `main` HEAD with the full suite; if so it skips all product jobs (the required gate still reports green), so the nightly only does native work when `main` changed. Unreadable evidence runs the full suite.

A TestFlight release checks CI evidence inside its upload job on the self-hosted Mac runner. That runner also runs CI's iOS job, so the workflow never waits for an in-progress CI run; `scripts/release-new-build-to-testflight.mjs` waits for `main`'s exact-commit CI to finish before it dispatches. External releases (`internal_only: false`) require a green exact-SHA `main` run (push, schedule, or dispatch) whose `Run unit and full UI tests` and `Clean Release build` steps succeeded. Internal-only releases (`internal_only: true`, the default) also accept a green exact-SHA `main` run whose `Run unit and smoke UI tests` and `Clean Release build` steps succeeded. All required jobs must succeed. Only excluded Android and Safari builds and the PR-only Xcode Cloud wait may be skipped. A newer non-green run forces release tests.

## Xcode Cloud lane

CI uses the [shared v1 actions](https://github.com/hansbbans/ios-ci/tree/v1/actions) for lane selection, cloud polling, native validation results, the shared runner lock, orphan cleanup and the dedicated `Pigeon CI` simulator. The simulator action creates that device if needed and verifies the reservation before cleanup. Reserve this name for CI. The separate release and multi-device layout workflows keep their existing local helpers.

With `IOS_CI_LANE=cloud` and the required check configured, the first trusted pull request attempt waits for Xcode Cloud when native validation is selected. The repository has a `PigeonReaderPRSmoke` scheme and test plan. A cloud pass requires a skipped Mac job. A missing verdict requires a successful fallback on the Mac. A confirmed failure blocks CI. Reruns, main pushes, scheduled and manual runs use the Mac. Invalid lane, scope, verdict or job results fail the gate. Leave the wait runner on Linux to keep the Mac available.

Pigeon keeps its own workflow for product scopes and the exact step names used for TestFlight. In Xcode Cloud, `ci_post_clone.sh` generates the project and `ci_pre_xcodebuild.sh` checks display names and signing profiles. Both lanes use the Linux smoke-list and simulator fixtures. The Mac also checks the smoke pass count and first-party warnings. Shared settings are in `~/agent-kit/docs/ios-ci-lanes.md`.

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
