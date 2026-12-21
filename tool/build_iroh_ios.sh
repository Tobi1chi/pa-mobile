#!/bin/bash
set -euo pipefail
export PATH="$HOME/.cargo/bin:$PATH"
cd "${PA_IROH_SOURCE:-$SRCROOT/../../DSH-OpenPA/modules/pa-remote/iroh}"
archives=()
for arch in $ARCHS; do
  case "$PLATFORM_NAME-$arch" in
    iphoneos-arm64) target=aarch64-apple-ios ;;
    iphonesimulator-arm64) target=aarch64-apple-ios-sim ;;
    iphonesimulator-x86_64) target=x86_64-apple-ios ;;
    *) echo "Unsupported iOS target $PLATFORM_NAME-$arch" >&2; exit 2 ;;
  esac
  cargo rustc --locked --lib --target "$target" --release --crate-type staticlib
  archives+=("${CARGO_TARGET_DIR:-target}/$target/release/libpa_iroh.a")
done
xcrun lipo -create "${archives[@]}" -output "$DERIVED_FILE_DIR/libpa_iroh.a"
