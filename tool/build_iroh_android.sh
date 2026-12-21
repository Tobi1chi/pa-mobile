#!/bin/bash
set -euo pipefail
cd "$1"
output=$2
ndk=$3
case "$(uname -s)" in
  Darwin) host=darwin-x86_64 ;;
  Linux) host=linux-x86_64 ;;
  *) echo "Unsupported Android build host" >&2; exit 1 ;;
esac
bin="$ndk/toolchains/llvm/prebuilt/$host/bin"
profile=debug
if [[ "$5" != debug ]]; then profile=release; fi
for abi in $4; do
  case "$abi" in
    arm64-v8a) target=aarch64-linux-android; clang=$target ;;
    x86_64) target=x86_64-linux-android; clang=$target ;;
    armeabi-v7a) target=armv7-linux-androideabi; clang=armv7a-linux-androideabi ;;
    *) exit 2 ;;
  esac
  key=${target//-/_}
  upper=$(echo "$key" | tr '[:lower:]' '[:upper:]')
  env "CC_$key=$bin/${clang}24-clang" "AR_$key=$bin/llvm-ar" \
    "CARGO_TARGET_${upper}_LINKER=$bin/${clang}24-clang" \
    cargo build --locked --lib --target "$target" -j 5 --profile "${profile/debug/dev}"
  mkdir -p "$output/$abi"
  "$bin/llvm-strip" -o "$output/$abi/libpa_iroh.so" "${CARGO_TARGET_DIR:-target}/$target/$profile/libpa_iroh.so"
done
