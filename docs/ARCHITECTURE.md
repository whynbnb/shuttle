# Shutter Architecture

**English** | [简体中文](ARCHITECTURE.zh-CN.md)

See also: [Features](FEATURES.md) · [Development](DEVELOPMENT.md) ·
[Compatibility draft](COMPATIBILITY.md)

## Overview

Shutter uses a Rust networking core (`rust/shuttle_core`) compiled as a native
library and loaded by Flutter through FFI. Flutter owns UI state, settings and
chat/transfer presentation; the Rust side owns discovery, all sockets, file and
text transfers, crypto, persistent outboxes and resume metadata.

```
Flutter UI (lib/ui)
  └─ AppState (lib/state/app_state.dart)
       ├─ Dart FFI bridge (lib/bridge/) ── C ABI (rust/shuttle_core/src/lib.rs)
       │                                      └─ Rust core (tokio networking)
       └─ SharedPreferences / local JSON files
```

## Project layout

```
rust/shuttle_core/        Rust networking core (cdylib/staticlib), C ABI in src/lib.rs
  src/discovery.rs        scan policy, multi-interface multicast/broadcast, unicast replies
  src/server.rs           TCP receiver, parallel chunk writer, resume, receive rules
  src/sender.rs           TCP sender, handshake, work-stealing chunk scheduler, outboxes
  src/state.rs            shared state, config, persistence, events to Dart
  src/crypto.rs           X25519 + HKDF-SHA256 + AES-256-GCM encrypted transport
  src/net.rs              interface enumeration, address parsing and sanitization
  src/protocol.rs         wire frames, tolerant JSON structs, capabilities
  src/hash.rs             streaming 128-bit fingerprint
lib/bridge/               Dart FFI bindings, models and pairing payload helpers
lib/state/, lib/ui/       Flutter app state and custom UI
lib/pairing.dart          QR pairing payload encode/parse
lib/l10n/                 Localization (System / 中文 / English)
scripts/build_rust.sh     builds the macOS core and stages the dylib
scripts/build_rust_android.sh  cross-compiles the core for Android arm64-v8a
scripts/generate_app_icons.swift  regenerates all platform icons from assets/app_icon_source.png
assets/app_icon_source.png  square source artwork for app icons
tool/e2e.dart             end-to-end two-core discovery + transfer test
tool/e2e_reconnect.dart   kill/restart persistent outbox + resume test
docs/                     bilingual documentation
```

## Networking model

- **Discovery:** UDP announcements are sent from every active interface to
  IPv4/IPv6 multicast, the interface subnet broadcast and limited broadcast.
  Unsolicited packets get a direct unicast reply. Peers advertise all local
  addresses, remembered peers are probed per address, and manual/QR-added peers
  are probed every scan.
- **Control connection:** the sender connects via TCP, sends `K_HELLO`
  (Endpoint JSON), receives `K_HELLO_ACK`, then sends `K_MANIFEST`, `K_TEXT` or
  `K_ROOM_DELETE`. Incoming transfers are approved (or auto-accepted/trusted)
  before any filesystem write.
- **Data connections:** file chunks (4 MiB) are scheduled across parallel TCP
  connections. Each data connection begins with plaintext `K_DATA_HELLO` so the
  receiver can locate the active transfer, then streams `K_CHUNK` frames with
  per-chunk fingerprints. The receiver persists a chunk bitmap in
  `resume/*.json` and returns `K_NEED` with missing ranges so interrupted
  transfers resume.
- **Reliability:** address health/failover retries across peer IPs; room files
  and texts use persistent outboxes (`room_outbox.json`,
  `room_text_outbox.json`) retried to each target member; deletions use
  tombstones and `K_ROOM_DELETE`.
- **Optional encryption:** both sides advertise `e2ee`; ephemeral X25519 keys
  are exchanged in `K_HELLO`/`K_HELLO_ACK`; HKDF-SHA256 derives per-direction,
  per-connection keys; AES-256-GCM record encryption wraps control and data
  streams. Peers without `e2ee` stay on the plaintext baseline.

## Local persistence

Rust core data directory:

- `identity.txt` — persistent device ID
- `peers.json` — remembered peers
- `manual_peers.json` — manually added/paired peer addresses
- `room_outbox.json` — pending room file deliveries
- `room_text_outbox.json` — pending room text deliveries
- `resume/*.json` — chunk resume bitmaps keyed by content-derived session ID

Flutter side:

- `room_messages.json` — chat room history
- `transfers_history.json` — transfer history and retry source paths
- SharedPreferences — device/room/download settings, language, scan mode,
  auto-accept, trusted devices, receive rules, parallel connections

All persisted JSON follows tolerant decoding rules (unknown fields ignored,
missing optional fields defaulted).

## C ABI

`rust/shuttle_core/src/lib.rs` exposes a small C surface (`shuttle_init`,
`shuttle_start`, `shuttle_send`, `shuttle_get_peers`, `shuttle_cancel`,
`shuttle_respond`, `shuttle_add_peer`, `shuttle_scan_now`,
`shuttle_local_addresses`, …). Events are pushed to Dart through a
`NativeCallable.listener` callback. The Rust side transfers ownership of each
JSON string to Dart, which frees it via `shuttle_string_free`.

Additions to the C ABI are incremental; existing exported names are not removed
or renamed.
