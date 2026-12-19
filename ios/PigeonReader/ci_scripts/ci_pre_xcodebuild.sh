#!/bin/sh
# Xcode Cloud runs this before each xcodebuild step (CLAUDE.md, "CI lanes").
# It runs the two checks the Mac lane makes outside xcodebuild that no other
# job covers: the product display names and the signing profile mapping. A
# failure here fails the Xcode Cloud build.
# Never run on Xcode Cloud yet: the first cloud build may need changes here.
set -eu

# Only where the sources are (the test step runs without them), and only once.
[ "${CI_XCODEBUILD_ACTION:-}" = "build-for-testing" ] || exit 0
cd "${CI_PRIMARY_REPOSITORY_PATH:?}"

bash .github/scripts/verify-product-display-names.sh
bash .github/scripts/verify-provisioning-profile-mapping.sh
