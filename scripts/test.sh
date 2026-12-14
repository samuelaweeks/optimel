#!/bin/bash
# Run Optimel's unit tests (BackendTests), with the same settings as build.sh.
# The hardened runtime is turned off for the test build only: with it on, the
# test runner can't inject itself into the app host and hangs.
#
#   scripts/test.sh                          # all tests
#   scripts/test.sh -only-testing:BackendTests/OutputLocationTests
set -euo pipefail
cd "$(dirname "$0")/.."

TEAM="${DEVELOPMENT_TEAM:-82RHDZC5H3}"

exec xcodebuild \
    -project imageoptim/ImageOptim.xcodeproj \
    -scheme BackendTests \
    -configuration Debug \
    -derivedDataPath DerivedData \
    -allowProvisioningUpdates \
    DEVELOPMENT_TEAM="$TEAM" \
    CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY:-Apple Development}" \
    CODE_SIGN_STYLE=Automatic \
    MACOSX_DEPLOYMENT_TARGET=14.0 \
    ENABLE_HARDENED_RUNTIME=NO \
    "$@" test
