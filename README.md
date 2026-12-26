<p align="center">
  <img src="assets/app_icon_source.png" alt="Shuttle app icon" width="128" height="128">
</p>

# Shuttle · 齐达

**English** | [简体中文](README.zh-CN.md)

> Vibe-coded with DeepSeek V4.1 Flash 1214 / OpenCode / HITL.

Shuttle (齐达) is a LocalSend-style LAN file transfer and chat app with a
**Rust networking core** and a **Flutter UI**. It discovers nearby devices on
the local network and sends files, folders, text and chat-room messages without
a cloud account or internet connection.

## Features

- **LAN discovery** — multi-interface IPv4/IPv6 multicast, broadcast and
  unicast probing, manual peers, QR pairing and configurable scan modes.
- **Reliable transfers** — parallel streams, integrity checks, persistent
  resume, dedup, address failover, pause/resume/retry, history, trusted devices
  and receive rules.
- **Chat rooms & text** — shared room messages and files, offline outboxes,
  unread counts, synced deletion and history export.
- **Staging & drag-and-drop** — drag files onto the window on desktop or
  Android, review them in the staging area, then send to a device or the chat
  room.
- **Cross-platform** — macOS, Windows, Linux, Android and iOS targets; Android
  arm64-v8a APK; System / 中文 / English UI.
- **Security & background** — Android foreground service for background
  transfers and optional draft E2EE (X25519 / HKDF-SHA256 / AES-256-GCM).
- **LocalSend compatibility** — an isolated LocalSend v2 basic file transfer
  page in Rust that runs only while the page is open and stops completely when
  closed.

## Quick start

Requires Flutter and Rust. Full platform setup, tests and packaging live in the
[development guide](docs/DEVELOPMENT.md).

```bash
# macOS
flutter pub get
flutter run -d macos

# Android arm64-v8a
CARGO_NET_OFFLINE=true bash scripts/build_rust_android.sh
flutter build apk --release --split-per-abi --target-platform android-arm64
```

## Documentation

Detailed behavior and technical references are maintained bilingually in
[`docs/`](docs):

| Topic | English | 简体中文 |
| --- | --- | --- |
| Features | [`docs/FEATURES.md`](docs/FEATURES.md) | [`docs/FEATURES.zh-CN.md`](docs/FEATURES.zh-CN.md) |
| Architecture & C ABI | [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | [`docs/ARCHITECTURE.zh-CN.md`](docs/ARCHITECTURE.zh-CN.md) |
| Build, run & test | [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md) | [`docs/DEVELOPMENT.zh-CN.md`](docs/DEVELOPMENT.zh-CN.md) |
| Compatibility draft | [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md) | [`docs/COMPATIBILITY.zh-CN.md`](docs/COMPATIBILITY.zh-CN.md) |

## Status

Pre-1.0: the wire protocol is **not frozen yet**, and the optional E2EE draft
protects against passive eavesdropping only. See the
[compatibility draft](docs/COMPATIBILITY.md).

> Android runtime behavior (foreground service, notifications, camera QR
> scanning and background operation) still requires verification on a physical
> device.

## License

Licensed under the [GNU General Public License v3.0](LICENSE).
