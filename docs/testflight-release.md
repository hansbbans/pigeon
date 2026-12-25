# Pigeon TestFlight workflow

Pigeon has a manual GitHub Actions workflow at `.github/workflows/release-testflight.yml`. It runs on the repository-scoped Apple Silicon Mac runner labeled `pigeon-ci`; it does not use GitHub-hosted macOS minutes and it never uploads automatically after a push or merge.

Each run checks out the exact dispatched `main` commit (not the current `main`, which can move while the job queues behind pull request CI for the runner) and checks its CI evidence. Release reuses a green `CI` run on `main` for that exact commit whose Worker checks, release-tooling fixtures, scope and gate jobs, and clean Release build succeeded, together with a UI suite. Internal-only releases (`internal_only: true`, the default) accept the smoke suite (`Run unit and smoke UI tests`) on pushes to `main` that select native validation. External releases need the full suite (`Run unit and full UI tests`): the nightly scheduled run, or a `workflow_dispatch` run with `ui_suite: full`. Only excluded Android and Safari builds and the PR-only `Xcode Cloud result` may be skipped. Any failed job blocks reuse. Pull request runs never qualify.

The release and CI's iOS job share the one `pigeon-ci` runner, so the workflow never waits for CI: a release that reaches the runner before CI's iOS job would hold the runner that job needs. The release script below waits instead, on your machine, before it dispatches: until `main`'s exact commit has no CI run in progress (up to an hour, with 90 seconds for a just-merged commit's push run to appear), following `main` if it moves. A manual dispatch while CI is running gets no reuse and runs the tests itself. The gate walks the commit's `main` runs newest first, passes over green runs without the full suite (smoke pushes, nightlies skipped because the commit was already proven), and stops at the first run that is not green. The always-reported `CI required validation` check can pass with native validation intentionally skipped for documentation, release-tooling, or backend-only changes; that green check alone never qualifies for release reuse. PR runs, other branches/workflows, smoke-only runs for an external release, skipped required jobs, incomplete or failed runs, changed attempts, and unavailable API evidence do not qualify: release runs the full Worker tests and every simulator test (the whole scheme, no `-only-testing`) instead. Internal-only releases skip the `PigeonMotionPerformanceUITests` hitch benchmarks there, which the nightly runs. To skip those tests, release an internal build after the commit's push CI has passed; for an external release, release after the nightly has run on the current `main`, or dispatch `CI` on `main` with `ui_suite: full` and wait for it to pass. Runs from before the smoke/full split used the step name `Run unit and UI tests` and are not reused. The `force_full_tests` dispatch option always runs those tests. Every mode regenerates the iOS project, archives the universal iPhone/iPad app, uploads it once, and verifies the exact build and tester access. The first release should leave `internal_only` enabled.

CI uses the dedicated `Pigeon CI` simulator. Release jobs reserve an idle simulator and record its ownership before booting it. Tests run without parallel simulator workers. An always-running cleanup step verifies that no test process or manual Simulator session is using the device, shuts down only the device booted by that job, and verifies its final state. Devices already booted before the job are preserved; uncertain use is reported as a warning.

## Apple setup

Create or confirm these Apple resources before the first run:

- App Store Connect app (current external record): `Pigeon Reader` — the app now displays as `Pigeon`; rename the App Store Connect record separately when authorized.
- Explicit App ID: `com.hans.pigeon.reader`
- Embedded WidgetKit App ID: `com.hans.pigeon.reader.widgets`
- Embedded Share Extension App ID: `com.hans.pigeon.reader.share`
- App Group capability: `group.com.hans.pigeon.reader` on all three App IDs
- An Apple Distribution certificate with its private key, exported as a password-protected `.p12`
- App Store Connect provisioning profiles for all three App IDs, created with that distribution certificate and including the App Group capability
- An App Store Connect team API key with permission to upload builds and read/manage TestFlight builds, beta groups, and testers

The profile must be an App Store profile, not a development or Ad Hoc profile. If app capabilities change later, regenerate the profile before releasing.

## GitHub environment and secrets

Create a GitHub environment named `testflight`. Optional required reviewers provide an extra approval before the signing credentials become available.

Add these Actions secrets to the repository or the `testflight` environment:

- `APPLE_TEAM_ID`: Apple Developer team identifier
- `APP_STORE_CONNECT_KEY_ID`: App Store Connect API key identifier
- `APP_STORE_CONNECT_ISSUER_ID`: App Store Connect API issuer identifier
- `APP_STORE_CONNECT_PRIVATE_KEY`: complete contents of the downloaded `.p8` API key
- `BUILD_CERTIFICATE_BASE64`: base64-encoded Apple Distribution `.p12`
- `P12_PASSWORD`: password used when exporting the `.p12`
- `APP_PROVISION_PROFILE_BASE64`: base64-encoded App Store provisioning profile for `com.hans.pigeon.reader` with the App Group capability
- `APP_PROVISION_PROFILE_WIDGETS_BASE64`: base64-encoded App Store provisioning profile for `com.hans.pigeon.reader.widgets` with the App Group capability
- `APP_PROVISION_PROFILE_SHARE_BASE64`: base64-encoded App Store provisioning profile for `com.hans.pigeon.reader.share` with the App Group capability

Example secret-loading commands, run from a trusted Mac without printing the credential contents:

```bash
gh secret set APPLE_TEAM_ID
gh secret set APP_STORE_CONNECT_KEY_ID
gh secret set APP_STORE_CONNECT_ISSUER_ID
gh secret set P12_PASSWORD
gh secret set APP_STORE_CONNECT_PRIVATE_KEY < AuthKey_EXAMPLE.p8
base64 < PigeonDistribution.p12 | tr -d '\n' | gh secret set BUILD_CERTIFICATE_BASE64
base64 < PigeonReader.mobileprovision | tr -d '\n' | gh secret set APP_PROVISION_PROFILE_BASE64
base64 < PigeonWidgets.mobileprovision | tr -d '\n' | gh secret set APP_PROVISION_PROFILE_WIDGETS_BASE64
base64 < PigeonShareExtension.mobileprovision | tr -d '\n' | gh secret set APP_PROVISION_PROFILE_SHARE_BASE64
```

## Self-hosted runner

Register a repository-scoped macOS Apple Silicon runner with the custom label `pigeon-ci`, then install it as a service. It needs Xcode 26 or newer, XcodeGen, Node.js, npm, an available iPhone simulator, and enough disk space for an archive. Keep the runner dedicated to this private repository; do not expose it to fork pull requests.

The workflow creates a uniquely named temporary keychain and release directory for each run. It restores the runner's previous keychain search list and any same-UUID provisioning profile, then removes only the signing files installed by that run. It deliberately does not clear the runner's other keychains, profiles, or global package caches.

## Release

From GitHub Actions, select `Release to TestFlight` on `main` and choose `Run workflow`. The optional marketing version overrides the checked-in `1.0`; the build number is generated from the GitHub run number and retry count.

The workflow has two jobs:

1. `upload` checks exact-commit CI evidence, runs tests when needed, then archives, exports, and performs exactly one TestFlight upload. It records the marketing version, archive build number, and CI reuse evidence as job outputs and removes the temporary keychain, profiles, certificate, private-key file, and release directory in its final cleanup step. Simulator selection and cleanup are skipped only when CI reuse skips simulator tests; existing two-job build limits and simulator ownership protections remain in place.
2. `verify` runs only after a successful upload. The repository-owned `scripts/app-store-connect-verify.mjs` creates a short-lived App Store Connect JWT with the existing key, issuer, and private-key secrets; resolves the app by `com.hans.pigeon.reader`; polls the exact workflow-derived build until it is `VALID`; fails immediately for `FAILED` or `INVALID` and clearly on timeout; resolves the exact `Pigeon Internal` group; attaches the build through the official beta-group/build relationship when necessary; verifies that relationship and at least one tester; and writes the app, bundle, version, build, processing, group, and tester evidence to the step summary.

The API verifier retries transient `429` and `5xx` reads, honors `Retry-After` when present, and uses a JWT lifetime below App Store Connect's limit. Relationship attachment is idempotent: after a conflict or ambiguous server response it re-reads the group's builds with bounded backoff and accepts the operation only when the exact build is present. After a successful attach it waits for the same exact relationship to propagate. A group with `hasAccessToAllBuilds` does not receive a duplicate attach request, but it is still polled until the exact build is listed; an absent relationship is never summarized as covered.

If verification fails after the upload job succeeds, rerun only the failed `verify` job. GitHub Actions retains the successful upload job and its outputs, so verification retries do not upload a second build. Do not rerun the entire workflow after an upload has succeeded unless a new build is intentionally authorized. This path uses the App Store Connect API directly; it has no browser login, cookie import, or third-party release service. A successful upload still needs the verification job to finish before it is reported as available to testers.

## Quiet monitoring from Codex or a terminal

Use Node.js 22+ and an authenticated `gh` CLI. This command releases remote `main`; it does not commit, push, merge, or release a local feature branch:

```bash
node scripts/release-new-build-to-testflight.mjs \
  --monitor-state /tmp/pigeon-release-request.json \
  --monitor-receipt /tmp/pigeon-release-receipt.json
```

The wrapper first waits for `main`'s CI as described above (skipped with `--force-full-tests`), then resolves the exact remote main SHA, saves a unique request before dispatch, passes that SHA as `expected_sha`, dispatches once, and quietly polls the identified workflow. The workflow rejects a changed dispatch SHA or checkout before any tests, signing, archive or upload. Direct manual dispatches can leave the optional `expected_sha` input blank. The wrapper prints one final `testflight-monitor/v1` JSON receipt and writes it to the receipt file. A successful receipt proves the matching run, attempt, request and SHA, upload, `VALID` processing, exact `Pigeon Internal` build relationship, and at least one tester. The verification job emits the same receipt as a structured log marker and an optional artifact; artifact quota failures do not invalidate verified tester access, and the wrapper falls back to the exact attempt's verification log.

To continue after a timeout, network error, or verification-only retry, reuse the saved request:

```bash
node scripts/release-new-build-to-testflight.mjs \
  --resume-monitor /tmp/pigeon-release-request.json \
  --monitor-receipt /tmp/pigeon-release-receipt.json
```

Resume only reads GitHub and downloads evidence. Existing state refuses another dispatch. Unknown dispatch responses, failed/cancelled runs, wrong SHAs, missing receipts and timeouts produce `needs_attention`, preserve the request/run identity, and never trigger an automatic re-upload. If main advances between resolution and dispatch, the workflow stops before uploading and the wrapper preserves the run identity. Partial receipts distinguish proven archive/export/upload success from unknown processing/tester access; upload failures stay unknown because acceptance could already have happened. Optional new-release flags are `--force-full-tests`, `--marketing-version 1.0.1`, and `--internal-only true|false`; monitoring defaults to a two-hour timeout and 30-second interval, adjustable with `--timeout SECONDS` and `--interval SECONDS`. Resume rejects flags that would change the saved release request.

These changes take effect only after this workflow and its helpers reach GitHub `main`. Local fixture tests do not prove a live fast-path release; the first authorized release must confirm CI reuse, unchanged archive/upload behavior, and receipt retrieval without creating a second upload.
