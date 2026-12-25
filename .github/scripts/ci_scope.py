#!/usr/bin/env python3
"""Conservative CI scope and the always-reported required validation gate."""
import argparse
import json
import os
from pathlib import Path, PurePosixPath
import subprocess

RELEASE_TOOLING = {
    "pigeon": {
        "scripts/app-store-connect-verify.mjs", "scripts/release-new-build-to-testflight.mjs",
        "scripts/require-testflight-commit.sh", "scripts/testflight-ci-gate.mjs",
        "test/app-store-connect-verify.test.mjs", "test/testflight-ci-gate.test.mjs",
        "test/testflight-release-monitor.test.mjs",
    },
    "todomd": {
        "scripts/release_new_build_to_testflight.sh", "scripts/testflight_monitor.rb",
        "scripts/tests/testflight_monitor_test.rb", "Tools/assign_testflight_groups.rb",
        "Tools/test_assign_testflight_groups.rb", "Tests/Tools/AssignTestFlightGroupsTests.rb",
        "Tests/Tools/TestFlightDispatchPayloadTests.rb",
    },
    "swole": {
        "scripts/release_new_build_to_testflight.sh", "scripts/release_testflight.sh",
        "scripts/ship_to_testflight_github.sh", "scripts/testflight_monitor.rb",
        "scripts/tests/testflight_monitor_test.rb", "scripts/test_release_testflight.sh",
        "scripts/test_release_testflight_mock_curl.sh", "scripts/test_release_testflight_mock_ruby.sh",
    },
}
ROOT_DOCS = {
    "README.md", "AGENTS.md", "CLAUDE.md", "CHANGELOG.md", "DESIGN.md", "ROADMAP.md", "TODOS.md",
    "todo-md-spec.md", "perspectives-user-stories.md",
}
PIGEON_DOC_DIRS = {
    "00-master-plan", "01-architecture", "02-email-ingestion", "03-parsing-engine",
    "04-storage", "05-rss-serving", "06-feed-management", "07-custom-parsing-rules", "08-testing",
    "09-deployment", "10-future", "tasks",
}

# Test fixture directories bundled into PigeonReaderTests (see project.yml).
PIGEON_SHARED_FIXTURE_DIRS = ("test/fixtures/api-contract/", "test/fixtures/transcript/", "test/fixtures/reader/")
PIGEON_DOCS = {"android/README.md", "extension/README.md", "ios/PigeonReader/README.md"}
ANDROID_SHARED_INPUTS = ("test/fixtures/api-contract/", "ios/PigeonReader/PigeonReader/Resources/Fonts/")
ANDROID_WORKFLOW = ".github/workflows/android.yml"  # Also classify its deletion and older change ranges.
WORKER_FILES = {
    "package.json", "package-lock.json", "tsconfig.json", "wrangler.toml", "wrangler.recommendations.toml",
    "scripts/dev-workers.mjs", "scripts/reading-log-report.mjs", "scripts/visual-check.mjs",
}
PIGEON_JOBS = ("worker", "extension", "android", "safari")


def classify(repo, paths, force_full=False):
    if repo not in RELEASE_TOOLING:
        raise ValueError("Unsupported repository")
    native = force_full or not paths
    worker = native and repo == "pigeon"
    android = extension = worker
    unknown = []
    for path in paths:
        parts = PurePosixPath(path).parts
        valid = parts and not path.startswith("/") and ".." not in parts
        doc_dir = valid and (parts[0] == "docs" or (repo == "pigeon" and parts[0] in PIGEON_DOC_DIRS))
        docs = valid and path.endswith(".md") and (path in ROOT_DOCS or doc_dir or path in {"SwoleMCP/README.md", "scripts/testflight-monitor.md"})
        if docs or path in RELEASE_TOOLING[repo]:
            continue
        if valid and repo == "pigeon":
            if path in PIGEON_DOCS:
                continue
            if path.startswith("android/") or path == ANDROID_WORKFLOW:
                android = True
                continue
            if path.startswith(ANDROID_SHARED_INPUTS) or path in {".github/workflows/ci.yml", ".github/scripts/ci_scope.py"}:
                android = True
            if path.startswith("extension/"):
                extension = True
                continue
            if path.startswith(PIGEON_SHARED_FIXTURE_DIRS):
                native = worker = True
                continue
        backend = valid and repo == "pigeon" and (
            path in WORKER_FILES or
            (path.startswith("src/") and path.endswith(".ts")) or
            (path.startswith("test/") and (path.endswith(".ts") or path.startswith("test/fixtures/"))) or
            (path.startswith("migrations/") and path.endswith(".sql"))
        )
        if backend:
            worker = True
        else:
            native = True
            worker = repo == "pigeon"
            unknown.append(path)
    result = {"native": native, "worker": worker, "unknown": unknown}
    if repo == "pigeon":
        # Native main runs must still prove both npm packages for release reuse.
        result.update(android=android, extension=extension or native)
    return result


def safari_scope(repo, paths, force_full=False):
    """Pigeon's Safari container app (extension/safari/) builds when its
    sources or build script change, when CI itself changes (.github/), on
    full validation, and when a path is not a plain repository path."""
    if repo != "pigeon":
        return False
    if force_full or not paths:
        return True
    for path in paths:
        parts = PurePosixPath(path).parts
        if not parts or path.startswith("/") or ".." in parts:
            return True
        if path == ANDROID_WORKFLOW:
            continue
        if parts[0] == ".github" or path.startswith("extension/safari/") or path == "extension/scripts/build-safari.sh":
            return True
    return False


def changed_paths(event_name, event):
    if event_name == "pull_request":
        base = event["pull_request"]["base"]["sha"]
        head = event["pull_request"]["head"]["sha"]
        revisions = f"{base}...{head}"
    elif event_name == "push":
        base, head = event["before"], event["after"]
        if base == "0" * 40:
            raise ValueError("Initial push has no trustworthy baseline")
        revisions = f"{base}..{head}"
    else:
        raise ValueError("Scheduled/manual CI requires full validation")
    # No rename detection: both deleted and added paths participate in scope.
    payload = subprocess.check_output(["git", "diff", "--name-only", "--no-renames", "-z", revisions, "--"])
    return [p.decode("utf-8") for p in payload.split(b"\0") if p]


def ui_suite(event_name, event):
    """Pull requests and main pushes run smoke UI tests; anything else runs every UI test."""
    if event_name in ("pull_request", "push"):
        return "smoke"
    if event_name == "workflow_dispatch" and (event.get("inputs") or {}).get("ui_suite") == "smoke":
        return "smoke"
    return "full"


def scope(repo):
    suite = "full"
    try:
        event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
        suite = ui_suite(os.environ["GITHUB_EVENT_NAME"], event)
        paths = changed_paths(os.environ["GITHUB_EVENT_NAME"], event)
        result = classify(repo, paths)
        safari = safari_scope(repo, paths)
        reason = "Changed paths classified conservatively."
    except (KeyError, ValueError, OSError, subprocess.CalledProcessError) as error:
        result = classify(repo, [], force_full=True)
        safari = safari_scope(repo, [], force_full=True)
        paths = []
        reason = f"Full validation: baseline unavailable ({type(error).__name__})."
    if repo == "pigeon":
        result["safari"] = safari
    jobs = ("native", *PIGEON_JOBS) if repo == "pigeon" else ("native", "worker")
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        for job in jobs:
            output.write(f"{job}={str(result[job]).lower()}\n")
        output.write(f"ui_suite={suite}\n")
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        summary.write("### CI validation scope\n\n" + reason + "\n\n")
        summary.write(f"UI suite: {suite}. Selected jobs: " + (", ".join(job for job in jobs if result[job]) or "tooling only") + ".\n\n")
        # JSON keeps newlines/control characters in filenames out of Markdown.
        summary.write("Changed paths: `" + json.dumps(paths).replace("`", "\\u0060") + "`\n")
    print(json.dumps(result))


def additional_gate_errors(repo, needs):
    """The shared ci-lane gate independently verifies native, cloud and lane."""
    errors = []
    for job in ("scope", "tooling"):
        if needs.get(job, {}).get("result") != "success":
            errors.append(f"{job} must succeed")
    outputs = needs.get("scope", {}).get("outputs", {})
    if repo == "pigeon" and outputs.get("ui_suite") not in ("full", "smoke"):
        errors.append("Missing/invalid ui_suite classification")
    for job in (PIGEON_JOBS if repo == "pigeon" else ()):
        required = outputs.get(job)
        result = needs.get(job, {}).get("result")
        if required not in ("true", "false"):
            errors.append(f"Missing/invalid {job} classification")
        elif result != ("success" if required == "true" else "skipped"):
            errors.append(f"{job}: expected {'success' if required == 'true' else 'intentional skip'}, received {result}")
    return errors


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["scope", "products"])
    parser.add_argument("--repo", required=True, choices=sorted(RELEASE_TOOLING))
    args = parser.parse_args()
    if args.mode == "scope":
        scope(args.repo)
    else:
        errors = additional_gate_errors(args.repo, json.loads(os.environ["NEEDS_JSON"]))
        for error in errors:
            print("::error::" + error)
        if errors:
            raise SystemExit(1)
        print("Tooling and selected non-iOS suites passed.")


if __name__ == "__main__":
    main()
