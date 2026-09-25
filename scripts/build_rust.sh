#!/usr/bin/env bash
# Builds the Rust networking core and stages the resulting dynamic library so
# the Flutter app can load it. Invoked manually and from the Xcode build phase.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CRATE="$ROOT/rust/shuttle_core"
PROFILE="release"
CARGO_FLAGS=(--release)

if [[ "${1:-}" == "debug" ]]; then
  PROFILE="debug"
  CARGO_FLAGS=()
fi

export CARGO_NET_OFFLINE="${CARGO_NET_OFFLINE:-true}"

echo "==> Building shuttle_core ($PROFILE)"
cargo build "${CARGO_FLAGS[@]}" --manifest-path "$CRATE/Cargo.toml"

DYLIB="$CRATE/target/$PROFILE/libshuttle_core.dylib"

# Ad-hoc sign so macOS will load it even inside a signed app bundle.
if command -v codesign >/dev/null 2>&1; then
  codesign --force --sign - "$DYLIB" >/dev/null 2>&1 || true
fi

# 1) Keep a copy in macos/Frameworks for reference/packaging.
DEST="$ROOT/macos/Frameworks"
mkdir -p "$DEST"
cp "$DYLIB" "$DEST/libshuttle_core.dylib"

# 2) When run from Xcode, place it inside the app bundle next to Flutter.framework.
if [[ -n "${BUILT_PRODUCTS_DIR:-}" && -n "${FRAMEWORKS_FOLDER_PATH:-}" ]]; then
  BUNDLE_DEST="$BUILT_PRODUCTS_DIR/$FRAMEWORKS_FOLDER_PATH"
  mkdir -p "$BUNDLE_DEST"
  cp "$DYLIB" "$BUNDLE_DEST/libshuttle_core.dylib"
  echo "==> Copied dylib to $BUNDLE_DEST"
fi

echo "==> Done: $DYLIB"
