#!/bin/bash
# Build cjpegli (Jpegli's encoder) and ssimulacra2 (a perceptual quality
# metric) as universal static executables. Called from Xcode's "Build Jpegli
# Tools" run-script phase.
#
# Separate from build-jpegli.sh, which builds the library jpegtran and
# jpegoptim link against; the tools need libpng and the developer-tools
# switch, which the library build doesn't.
#
# JPEG *input* is disabled (no system libjpeg gets linked): Optimel always
# feeds these tools PNGs it decoded itself with ImageIO.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_DIR="$SCRIPT_DIR/src"
BUILD_ROOT="$SCRIPT_DIR/build-tools"
OUTPUT_DIR="$BUILD_ROOT"

MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
export MACOSX_DEPLOYMENT_TARGET
ARCHS=(arm64 x86_64)
TOOLS=(cjpegli ssimulacra2)

for TOOL in cmake ninja; do
    if ! command -v "$TOOL" >/dev/null 2>&1; then
        echo "ERROR: $TOOL is required to build the Jpegli tools (brew install cmake ninja)" >&2
        exit 1
    fi
done

make -C "$SCRIPT_DIR" submodules >/dev/null
(cd "$SRC_DIR" && git submodule update --init third_party/libpng third_party/zlib >/dev/null)

mkdir -p "$OUTPUT_DIR"
source "$SCRIPT_DIR/../scripts/build-cache.sh"

MARKER="$OUTPUT_DIR/.build_marker"
BUILD_SIGNATURE=$(build_cache_signature \
    "$0" \
    "deployment-target=$MACOSX_DEPLOYMENT_TARGET;archs=${ARCHS[*]}" \
    "$SRC_DIR")
OUTPUTS=()
for TOOL in "${TOOLS[@]}"; do OUTPUTS+=("$OUTPUT_DIR/$TOOL"); done
if build_cache_is_current "$MARKER" "$BUILD_SIGNATURE" "${OUTPUTS[@]}"; then
    echo "jpegli-tools: already built (up to date)"
    exit 0
fi

build_arch() {
    local ARCH=$1
    local BUILD_DIR="$BUILD_ROOT/$ARCH"
    echo "jpegli-tools: building for $ARCH..."
    mkdir -p "$BUILD_DIR"
    cmake -S "$SRC_DIR" -B "$BUILD_DIR" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_OSX_ARCHITECTURES="$ARCH" \
        -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET" \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        -DBUILD_SHARED_LIBS=OFF \
        -DJPEGLI_STATIC=ON \
        -DJPEGLI_ENABLE_JPEGLI_LIBJPEG=OFF \
        -DJPEGLI_ENABLE_TOOLS=ON \
        -DJPEGLI_ENABLE_DEVTOOLS=ON \
        -DJPEGLI_ENABLE_MANPAGES=OFF \
        -DJPEGLI_ENABLE_BENCHMARK=OFF \
        -DJPEGLI_ENABLE_DOXYGEN=OFF \
        -DJPEGLI_ENABLE_SKCMS=OFF \
        -DJPEGLI_ENABLE_SJPEG=OFF \
        -DJPEGLI_ENABLE_OPENEXR=OFF \
        -DJPEGLI_ENABLE_JNI=OFF \
        -DJPEGLI_ENABLE_FUZZERS=OFF \
        -DJPEGLI_BUNDLE_LIBPNG=ON \
        -DBUILD_TESTING=OFF \
        -DCMAKE_DISABLE_FIND_PACKAGE_GIF=ON \
        -DCMAKE_DISABLE_FIND_PACKAGE_JPEG=ON \
        -G Ninja \
        2>&1 | tee "$BUILD_DIR/configure.log" | tail -3 \
        || { echo "ERROR: cmake configure failed, see $BUILD_DIR/configure.log" >&2; exit 1; }
    cmake --build "$BUILD_DIR" --target "${TOOLS[@]}" --config Release -- -j"$(sysctl -n hw.ncpu)" \
        2>&1 | tee "$BUILD_DIR/build.log" | tail -3 \
        || { echo "ERROR: cmake build failed, see $BUILD_DIR/build.log" >&2; exit 1; }
}

for ARCH in "${ARCHS[@]}"; do
    build_arch "$ARCH"
done

for TOOL in "${TOOLS[@]}"; do
    INPUTS=()
    for ARCH in "${ARCHS[@]}"; do
        INPUTS+=("$BUILD_ROOT/$ARCH/tools/$TOOL")
    done
    lipo -create "${INPUTS[@]}" -output "$OUTPUT_DIR/$TOOL"
    # Must not depend on anything outside the OS.
    if otool -L "$OUTPUT_DIR/$TOOL" | grep -v -e ':$' -e /usr/lib/ -e /System/Library/ >&2; then
        echo "ERROR: $TOOL links a non-system library" >&2
        exit 1
    fi
    echo "  Created: $OUTPUT_DIR/$TOOL"
done

build_cache_write "$MARKER" "$BUILD_SIGNATURE"
echo "jpegli-tools: build complete."
