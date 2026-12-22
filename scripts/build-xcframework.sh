#!/bin/sh
# SPDX-License-Identifier: LicenseRef-MITNC-1.0
# Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS
#
# Builds `Core/ScratchbufCore.xcframework` containing:
#   - aarch64-apple-ios       (iPhone & iPad hardware)
#   - aarch64-apple-ios-sim   (Apple Silicon iOS Simulator)

set -eu

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)"
CORE_DIR="$REPO_ROOT/Core/scratchbuf-core"
OUT_DIR="$REPO_ROOT/Core/ScratchbufCore.xcframework"
HEADERS_STAGE="$REPO_ROOT/build/xcframework-headers"
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-26.0}"

echo "==> Building scratchbuf-core for aarch64-apple-ios & aarch64-apple-ios-sim (iOS >= ${IPHONEOS_DEPLOYMENT_TARGET})"
cd "$CORE_DIR"
cargo build --release --target aarch64-apple-ios
cargo build --release --target aarch64-apple-ios-sim

rm -rf "$HEADERS_STAGE" "$OUT_DIR"
mkdir -p "$HEADERS_STAGE"
cp "$CORE_DIR/include/scratchbuf_core.h" "$HEADERS_STAGE/scratchbuf_core.h"
cat > "$HEADERS_STAGE/module.modulemap" <<'EOF'
module ScratchbufCore {
    header "scratchbuf_core.h"
    export *
}
EOF

echo "==> Packaging Core/ScratchbufCore.xcframework"
xcodebuild -create-xcframework \
    -library "$CORE_DIR/target/aarch64-apple-ios/release/libscratchbuf_core.a" \
    -headers "$HEADERS_STAGE" \
    -library "$CORE_DIR/target/aarch64-apple-ios-sim/release/libscratchbuf_core.a" \
    -headers "$HEADERS_STAGE" \
    -output "$OUT_DIR"

echo "==> Ready: $OUT_DIR"
