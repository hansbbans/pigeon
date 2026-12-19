#!/bin/sh
# Xcode Cloud runs this right after cloning (CLAUDE.md, "CI lanes").
# Never run on Xcode Cloud yet: the first cloud build may need changes here.
set -eu

# The Mac lane regenerates PigeonReader.xcodeproj and the Info.plists from
# project.yml before it builds, so a file added without regenerating is still
# built and tested. Do the same here; otherwise Xcode Cloud would test the
# committed project and could miss a new test file.
cd "$(dirname "$0")/.."
if ! command -v xcodegen >/dev/null 2>&1; then
  HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install xcodegen
fi
xcodegen generate
