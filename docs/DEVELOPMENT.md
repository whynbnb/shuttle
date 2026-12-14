# Shuttle Development Guide

**English** | [简体中文](DEVELOPMENT.zh-CN.md)

See also: [Features](FEATURES.md) · [Architecture](ARCHITECTURE.md) ·
[Compatibility draft](COMPATIBILITY.md)

## Requirements

- Flutter SDK
- Rust toolchain
- macOS: Xcode (the target runs `scripts/build_rust.sh` before every build)
- Android: Android SDK + NDK (auto-detected, or set `ANDROID_NDK_HOME`)

## Build and run

### macOS

```bash
flutter pub get
flutter run -d macos          # builds Rust + bundles libshuttle_core.dylib
```

The build scripts default to offline Cargo mode (`CARGO_NET_OFFLINE=true`). If
you need online dependency resolution, run the build script once with
`CARGO_NET_OFFLINE=false`.

### Android (arm64-v8a)

```bash
CARGO_NET_OFFLINE=true bash scripts/build_rust_android.sh
flutter build apk --release --split-per-abi --target-platform android-arm64
```

The release APK is produced under
`build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`.

## Testing

Rust unit and integration tests (protocol tolerance, legacy peers, crypto,
discovery policies, address parsing):

```bash
cargo test --manifest-path rust/shuttle_core/Cargo.toml
```

Flutter tests and static analysis:

```bash
flutter test
flutter analyze
```

End-to-end test: spins up two independent cores on separate ports, discovers
them, and verifies file, nested folder, text, chat room and delete sync
byte-for-byte:

```bash
bash scripts/build_rust.sh
dart run tool/e2e.dart
```

Resilience test: kills the receiver mid-transfer (then the sender while a room
outbox job is pending), restarts both cores, and verifies persistent outbox and
chunk bitmap resume the same transfer byte-for-byte:

```bash
dart run tool/e2e_reconnect.dart
```

## Notes

- Android runtime testing (foreground service, notifications, camera QR scanning
  and background behavior) still needs verification on a physical device.
- The wire protocol is not frozen yet; see the compatibility document before
  changing wire formats or capabilities.
- The current E2EE draft is unauthenticated (X25519 ephemeral keys only); do not
  treat it as protection against active MITM until pairing fingerprints are
  bound.
