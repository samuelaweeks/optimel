#!/bin/bash
# Build Optimel from the command line.
#
#   scripts/build.sh            # Release build, signed for local development
#   CONFIGURATION=Debug scripts/build.sh
#
# The vendored Sparkle submodule still carries upstream ImageOptim's signing
# team and a macOS 10.15 deployment target, which Xcode 27 rejects, so those
# are overridden here for every target.
set -euo pipefail
cd "$(dirname "$0")/.."

TEAM="${DEVELOPMENT_TEAM:-82RHDZC5H3}"
CONFIGURATION="${CONFIGURATION:-Release}"
IDENTITY="${CODE_SIGN_IDENTITY:-Apple Development}"

COMMON=(
    -project imageoptim/ImageOptim.xcodeproj
    -configuration "$CONFIGURATION"
    -derivedDataPath DerivedData
    -allowProvisioningUpdates
    DEVELOPMENT_TEAM="$TEAM"
    CODE_SIGN_IDENTITY="$IDENTITY"
    CODE_SIGN_STYLE=Automatic
    MACOSX_DEPLOYMENT_TARGET=14.0
)

# Nested submodules that the Xcode build doesn't fetch itself.
git -C pngquant/src submodule update --init --quiet
git -C Sparkle submodule update --init --quiet
make -s -C libjpeg submodules

# Fetch vendored sources first. Building everything at once races: Xcode scans
# a target's inputs while its "download" dependency is still unpacking them.
xcodebuild "${COMMON[@]}" -scheme downloads build

exec xcodebuild "${COMMON[@]}" \
    -scheme ImageOptim \
    "$@" build
