# Shuttle · 齐达

**English** | [简体中文](README.zh-CN.md)

Shuttle (齐达) is a LocalSend-style LAN file transfer and chat tool with a
**Rust networking core** and a Flutter UI. All discovery, sockets and transfer
I/O live in `rust/shuttle_core`; Flutter only renders the interface.

## Highlights

- **Bidirectional, multi-interface discovery** — every active IPv4/IPv6 address,
  per-interface multicast and broadcast, unicast replies, remembered/manual
  peers, QR pairing, IPv6 link-local scopes and four scan modes.
- **Fast, resilient transfers** — parallel TCP streams, 4 MiB chunks with
  per-chunk verification, durable resume, dedup, address failover, pause/resume,
  retry, transfer history, trusted devices and receive rules.
- **Chat rooms** — shared room texts/files, unread counts, synced deletion,
  export/clear, and persistent outboxes for offline texts and files.
- **Background and security** — Android foreground service for background
  transfers; optional X25519 + HKDF-SHA256 + AES-256-GCM transport encryption
  (draft, unauthenticated).
- **Cross-platform UX** — responsive phone/tablet/desktop layouts with a
  drag-and-drop staging area on desktop and Android, macOS/Windows/Linux/
  Android/iOS targets, Android arm64-v8a APK, System/中文/English localization.

## Quick start

```bash
# macOS
flutter pub get
flutter run -d macos

# Android arm64-v8a
CARGO_NET_OFFLINE=true bash scripts/build_rust_android.sh
flutter build apk --release --split-per-abi --target-platform android-arm64
```

Run tests:

```bash
cargo test --manifest-path rust/shuttle_core/Cargo.toml
flutter test && flutter analyze
dart run tool/e2e.dart
dart run tool/e2e_reconnect.dart
```

## Documentation

| Topic | English | 简体中文 |
| --- | --- | --- |
| Features | [`docs/FEATURES.md`](docs/FEATURES.md) | [`docs/FEATURES.zh-CN.md`](docs/FEATURES.zh-CN.md) |
| Architecture & C ABI | [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | [`docs/ARCHITECTURE.zh-CN.md`](docs/ARCHITECTURE.zh-CN.md) |
| Build, run & test | [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md) | [`docs/DEVELOPMENT.zh-CN.md`](docs/DEVELOPMENT.zh-CN.md) |
| Compatibility draft | [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md) | [`docs/COMPATIBILITY.zh-CN.md`](docs/COMPATIBILITY.zh-CN.md) |

## Status

Pre-1.0: the wire protocol is **not frozen yet**; the draft compatibility rules
live in the compatibility doc. The current E2EE draft protects against passive
eavesdropping only and does not yet authenticate peers against active MITM.

> Android runtime behavior (foreground service, notifications, camera QR
> scanning and background operation) still requires verification on a physical
> device.
