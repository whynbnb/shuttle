#!/usr/bin/env bash
# Builds the Rust networking core for Android (arm64-v8a / aarch64-linux-android)
# and stages libshuttle_core.so into the app's jniLibs folder.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CRATE="$ROOT/rust/shuttle_core"

# Locate the NDK.
if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
  SDK="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Android/Sdk}}"
  ANDROID_NDK_HOME="$(ls -d "$SDK"/ndk/* 2>/dev/null | sort -V | tail -1 || true)"
fi
if [[ -z "${ANDROID_NDK_HOME:-}" || ! -d "$ANDROID_NDK_HOME" ]]; then
  echo "Android NDK not found. Set ANDROID_NDK_HOME." >&2
  exit 1
fi

HOST_TAG="darwin-x86_64"
if [[ ! -d "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$HOST_TAG" ]]; then
  HOST_TAG="$(ls "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" | head -1)"
fi
TOOLCHAIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$HOST_TAG"

# API 24 matches Flutter's default minSdk.
API="${ANDROID_API:-24}"
CC_BIN="$TOOLCHAIN/bin/aarch64-linux-android${API}-clang"

if [[ ! -x "$CC_BIN" ]]; then
  echo "Clang for aarch64-linux-android$API not found at $CC_BIN" >&2
  exit 1
fi

export CC_aarch64_linux_android="$CC_BIN"
export AR_aarch64_linux_android="$TOOLCHAIN/bin/llvm-ar"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CC_BIN"
export CARGO_NET_OFFLINE="${CARGO_NET_OFFLINE:-true}"

echo "==> Building shuttle_core for aarch64-linux-android (API $API)"
cargo build --release --target aarch64-linux-android --manifest-path "$CRATE/Cargo.toml"

SRC="$CRATE/target/aarch64-linux-android/release/libshuttle_core.so"
DEST="$ROOT/android/app/src/main/jniLibs/arm64-v8a"
mkdir -p "$DEST"
cp "$SRC" "$DEST/libshuttle_core.so"
"$TOOLCHAIN/bin/llvm-strip" "$DEST/libshuttle_core.so" 2>/dev/null || true

echo "==> Staged $DEST/libshuttle_core.so"
