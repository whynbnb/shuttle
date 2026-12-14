# Shuttle · 齐达

A distributed, peer-to-peer file transfer tool in the spirit of LocalSend — but
with a **Rust networking core** instead of Dart's built-in networking. Flutter is
only the UI; every packet, socket and byte of I/O lives in `rust/shuttle_core`.

The goal is to fix the two things that hurt LocalSend in practice:

1. **Slow / one-sided discovery** — "A sees B, but B cannot see A".
2. **Slow transfers** on fast LANs.

## How the hard problems are solved

### Discovery that is genuinely bidirectional

`rust/shuttle_core/src/discovery.rs`

* Enumerates **every** active non-loopback address (IPv4 + IPv6, including
  multiple IPs per NIC, secondary addresses and IPv4 link-local 169.254/16) via
  `getifaddrs(3)` and, on each one, sends an announce to:
  * the multicast group `224.0.0.167` (IPv4) / `ff02::167` (IPv6),
  * the subnet broadcast address of that interface,
  * the limited broadcast `255.255.255.255`.
* **Multi-IP / multi-homed hosts:** announces and TCP `K_HELLO` carry the full
  list of local addresses (`addresses`). Receivers merge every advertised IP,
  so a host with two IPs (e.g. Wi-Fi + Ethernet, LAN + VPN, multiple subnets) is
  reachable through all of them. Connection attempts race all known IPv4/IPv6
  addresses in parallel and newly learned addresses replace stale ones.
* **IPv6 link-local support:** observed `fe80::…` addresses keep their
  interface scope (`fe80::…%index`) and can be probed/connected on-link.
* Announces aggressively for the first ~15 s, then every 5 s.
* **Unicast reply guarantee:** whenever an unsolicited announce/probe arrives, the
  receiver answers with a *direct unicast* announce back at the sender. So as long
  as traffic flows in **either** direction — even if multicast/broadcast is
  filtered one way (the classic LocalSend symptom) — both peers learn about each
  other.
* **Incoming TCP also registers the peer**, so a successful connection alone is
  enough to populate both device lists.
* **Remembered peers** are persisted to `peers.json` and unicast-probed on
  startup (each address on its *own* discovery port), including IPv6 and every
  multi-IP address, so routed/VPN subnets and relaunches reconnect without
  relying on broadcast.
* **Manual peer address / QR pairing:** the home page `+` action accepts an IP
  or `IP:discovery_port` (including IPv6) and persists it to
  `manual_peers.json`; that address is unicast-probed on every scan. The QR
  button shows a pairing code containing all local addresses and can scan
  another device's code to add all of its addresses at once. Useful when
  VLAN/VPN isolation blocks multicast/broadcast and the peers have never met
  before.
* **Scan modes + timeout + manual rescan:** selectable in settings:
  * **Always:** keep scanning at 1 Hz continuously;
  * **Fast (desktop default):** 1 Hz for the first 60 s, then every 5 s;
  * **Medium (mobile default):** 1 Hz for the first 30 s, then every 15 s;
  * **Slow:** 1 Hz for the first 15 s, then every 30 s.
  Passive replies still discover devices in every mode. The home page refresh
  button (or `shuttle_scan_now`) triggers an immediate scan and reopens the
  active window for the selected mode.

### Fast transfers

`rust/shuttle_core/src/server.rs`, `sender.rs`

* A raw binary TCP protocol with length-prefixed frames — no HTTP, no JSON/base64
  payloads.
* Files are split into 4 MiB chunks and streamed over up to **N parallel TCP
  connections** (default 8) with `TCP_NODELAY`, giving throughput that scales with
  network capacity instead of a single serial stream.
* Each chunk carries a fast 128-bit fingerprint and is acknowledged, so a corrupt
  chunk is retried instead of failing the whole transfer.
* **Resume:** received chunks are recorded in a bitmap keyed by a content-derived
  session id; an interrupted transfer continues where it left off.
* **Dedup:** files already present (matching a quick size+head+tail fingerprint)
  are skipped entirely.
* **Receive rules:** optional “group files by sender” saves incoming files
  under a sanitized per-device subfolder; an optional per-transfer maximum
  receive size rejects oversized manifests with an explicit error before any
  file is created.
* **Trusted devices:** when auto-accept is disabled, accepting an incoming
  request can mark that device as trusted (persisted in SharedPreferences and
  passed to the Rust core), so later transfers from it skip the prompt.
  Trusted devices can be removed from Settings.
* **Android background transfers:** an active transfer (including room outbox
  jobs waiting for a peer) starts a `dataSync` foreground service with an
  ongoing notification so Android keeps the Rust sockets alive when the app is
  backgrounded or the screen turns off.

### Chat room

Devices using the same room name can exchange texts and files. Room history is
stored locally (`room_messages.json`), unread counts appear on the home screen,
and deletions propagate to online members. The chat page shows online members
and supports exporting the room history to a text file or clearing it (with
deletion synced to online peers). File messages use a persistent outbox and
resumable transfers so temporary disconnects recover automatically.

### Transport encryption

New builds advertise the optional `e2ee` capability and perform an ephemeral
X25519 key exchange inside the plaintext `K_HELLO`/`K_HELLO_ACK` handshake.
Both sides derive separate HKDF-SHA256 keys for each direction and connection
(control plus each data connection) and encrypt all subsequent frames and file
chunks with AES-256-GCM with per-key sequence nonces. Peers that do not
advertise `e2ee` (including legacy builds) keep using the plaintext baseline
protocol, so compatibility is preserved. This draft protects against passive
eavesdropping; it does not yet authenticate peer identity against an active
man-in-the-middle (planned alongside pairing fingerprint verification).

## Cross-version compatibility

The cross-version compatibility framework is in place (capability negotiation,
tolerant JSON decoding and baseline tests), but **the wire protocol is not
frozen yet** because Shuttle is still pre-1.0. The compatibility baseline will
be frozen at a formal release (planned around 1.0.0); until then breaking
protocol changes are still allowed. The draft rules, capability table and
future freeze/release checklist live in
[`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md).

## Layout

```
rust/shuttle_core/        Rust networking core (cdylib/staticlib), C ABI in src/lib.rs
  src/discovery.rs        interface enumeration + multicast/broadcast + unicast replies
  src/server.rs           TCP receiver, parallel chunk writer, resume
  src/sender.rs           TCP sender, work-stealing chunk scheduler
  src/state.rs            shared state + async event stream to Dart
  src/crypto.rs           X25519 + HKDF + AES-256-GCM encrypted transport
  src/hash.rs             streaming 128-bit fingerprint
lib/bridge/               Dart FFI bindings + models
lib/state/, lib/ui/       Flutter app (custom UI)
scripts/build_rust.sh     builds the core and stages the dylib
tool/e2e.dart             end-to-end two-core discovery + transfer test
tool/e2e_reconnect.dart   mid-transfer kill/restart outbox + resume test
```

## Build & run (macOS)

Requires Flutter, Xcode and a Rust toolchain. The Xcode target runs
`scripts/build_rust.sh` automatically before every build.

```bash
flutter pub get
flutter run -d macos          # builds Rust + bundles libshuttle_core.dylib
```

If your Cargo registry needs the network, run the build script once with
`CARGO_NET_OFFLINE=false`.

## End-to-end test

Spins up two independent cores on separate ports, discovers them, and verifies a
10 MB multi-chunk transfer plus a nested folder transfer byte-for-byte:

```bash
bash scripts/build_rust.sh
dart run tool/e2e.dart
```

A second resilience test kills the receiver mid-transfer (and then the sender
while its room outbox job is pending), restarts both cores, and verifies the
persistent outbox and chunk bitmap resume the same transfer byte-for-byte:

```bash
dart run tool/e2e_reconnect.dart
```

## Notes on the C ABI

`lib.rs` exposes a small C surface (`shuttle_init`, `shuttle_start`,
`shuttle_send`, `shuttle_get_peers`, `shuttle_cancel`, `shuttle_respond`, …).
Events are pushed to Dart through a `NativeCallable.listener` callback; the Rust
side hands ownership of each JSON string to Dart, which frees it via
`shuttle_string_free`.
