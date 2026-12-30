#!/bin/sh
# SPDX-License-Identifier: LicenseRef-MITNC-1.0
# Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS
#
# Builds BOTH universal Apple Silicon XCFrameworks:
#   1. Core/ScratchbufCore.xcframework (from Core/scratchbuf-core)
#   2. Core/ScratchbufSync.xcframework (from Core/scratchbuf-sync)
# Each contains:
#   - aarch64-apple-ios       (iPhone & iPad hardware)
#   - aarch64-apple-ios-sim   (Apple Silicon iOS Simulator)

set -eu

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)"
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-26.0}"

build_xcframework() {
    CRATE_DIR="$1"
    LIB_NAME="$2"
    MODULE_NAME="$3"
    HEADER_NAME="$4"
    OUT_DIR="$5"
    HEADERS_STAGE="$6"

    echo "==> Building ${LIB_NAME} for aarch64-apple-ios & aarch64-apple-ios-sim (iOS >= ${IPHONEOS_DEPLOYMENT_TARGET})"
    (
        cd "$CRATE_DIR"
        cargo build --release --target aarch64-apple-ios
        cargo build --release --target aarch64-apple-ios-sim
    )

    rm -rf "$HEADERS_STAGE" "$OUT_DIR"
    mkdir -p "$HEADERS_STAGE/$MODULE_NAME"
    cp "$CRATE_DIR/include/$HEADER_NAME" "$HEADERS_STAGE/$MODULE_NAME/$HEADER_NAME"
    cat > "$HEADERS_STAGE/$MODULE_NAME/module.modulemap" <<EOF
module ${MODULE_NAME} {
    header "${HEADER_NAME}"
    export *
}
EOF

    echo "==> Packaging ${OUT_DIR}"
    xcodebuild -create-xcframework \
        -library "$CRATE_DIR/target/aarch64-apple-ios/release/lib${LIB_NAME}.a" \
        -headers "$HEADERS_STAGE" \
        -library "$CRATE_DIR/target/aarch64-apple-ios-sim/release/lib${LIB_NAME}.a" \
        -headers "$HEADERS_STAGE" \
        -output "$OUT_DIR"

    echo "==> Ready: $OUT_DIR"
}

build_xcframework \
    "$REPO_ROOT/Core/scratchbuf-core" \
    "scratchbuf_core" \
    "ScratchbufCore" \
    "scratchbuf_core.h" \
    "$REPO_ROOT/Core/ScratchbufCore.xcframework" \
    "$REPO_ROOT/build/xcframework-headers-core"

build_xcframework \
    "$REPO_ROOT/Core/scratchbuf-sync" \
    "scratchbuf_sync" \
    "ScratchbufSync" \
    "scratchbuf_sync.h" \
    "$REPO_ROOT/Core/ScratchbufSync.xcframework" \
    "$REPO_ROOT/build/xcframework-headers-sync"
