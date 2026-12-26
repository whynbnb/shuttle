# Shuttle Features

**English** | [简体中文](FEATURES.zh-CN.md)

See also: [Architecture](ARCHITECTURE.md) · [Development](DEVELOPMENT.md) ·
[Compatibility draft](COMPATIBILITY.md)

## Discovery and connectivity

- **Multi-interface discovery:** enumerates every active non-loopback address
  (IPv4 and IPv6, including multiple addresses per NIC, secondary addresses and
  IPv4 link-local `169.254/16`) via `getifaddrs(3)`. On each interface it sends
  announcements to:
  - multicast `224.0.0.167` (IPv4) and `ff02::167` (IPv6),
  - that interface's subnet broadcast address,
  - limited broadcast `255.255.255.255`.
- **Multi-IP / multi-homed hosts:** announcements and the `K_HELLO` handshake
  advertise all local addresses. Receivers merge every advertised IP, so hosts
  on Wi-Fi + Ethernet, LAN + VPN or multiple subnets are reachable through all
  of them. Connection attempts race known IPv4/IPv6 addresses in parallel, and
  newly learned addresses replace stale ones.
- **IPv6 link-local support:** observed `fe80::…` addresses retain their
  interface scope (`fe80::…%index`) and can be probed and connected on-link.
- **Bidirectional unicast guarantee:** unsolicited announces and probes always
  receive a direct unicast reply, so peers discover each other as long as
  traffic can flow in either direction. Incoming TCP connections also register
  the peer.
- **Remembered and manual peers:** known peers are persisted to `peers.json`
  and unicast-probed per address on every scan. The home page `+` action accepts
  an IP, `IP:port`, or IPv6 address (with optional scope) and persists it to
  `manual_peers.json`; useful for routed/VPN subnets where broadcast is blocked.
- **QR pairing:** shows a QR code containing all local addresses and port
  information, and can scan another device's code to add all of its addresses
  at once.
- **Discovery scan modes** (configurable in Settings):
  - **Always** — scan every 1 s continuously.
  - **Fast** (desktop default) — 1 Hz for the first 60 s, then every 5 s.
  - **Medium** (mobile default) — 1 Hz for the first 30 s, then every 15 s.
  - **Slow** — 1 Hz for the first 15 s, then every 30 s.
  Passive replies still discover devices in every mode. The refresh button (or
  `shuttle_scan_now`) triggers an immediate scan and reopens the active window.
- **Address health and failover:** success, failure and latency per peer address
  are tracked, recently failed addresses enter a short cooldown, and sends retry
  across alternate addresses automatically.

## Fast and resilient transfers

- **Raw binary TCP protocol** with length-prefixed frames — no HTTP, no
  JSON/base64 file payloads.
- **Parallel streams:** files are split into 4 MiB chunks and streamed over up
  to N parallel TCP connections (default 8, configurable 1–16) with
  `TCP_NODELAY`.
- **Per-chunk integrity:** each chunk carries a fast 128-bit fingerprint and is
  acknowledged; corrupt chunks are retried without failing the whole transfer.
  A final checksum verification guards completed transfers.
- **Durable resume:** received chunks are tracked in a bitmap keyed by a
  content-derived session ID, persisted atomically during transfer
  (`resume/*.json`) so interrupted transfers continue where they left off, even
  after a process kill or restart.
- **Dedup:** files that already exist with matching size and quick
  head/tail fingerprint are skipped.
- **Pause, resume, cancel and retry:** outgoing transfers can be paused and
  resumed from the receiver's chunk bitmap, and failed transfers can be retried
  using remembered source paths.
- **Transfer history:** persisted locally with open-file/open-folder actions;
  interrupted transfers from a previous process are surfaced clearly.
- **Receive rules:**
  - optional **group by sender** — save incoming files in a sanitized per-sender
    subfolder;
  - optional **maximum receive size** — reject oversized transfers with an
    explicit error before any file is created.
- **Approval before writes:** incoming requests require confirmation unless
  auto-accept is enabled; path traversal and symlink escapes are rejected.
- **Trusted devices:** accepting a request can mark that device as trusted
  (persisted in SharedPreferences and passed to the core) so future transfers
  from it skip the confirmation prompt. Managed in Settings.
- **Android background transfers:** active transfers (including room outbox jobs
  waiting for a peer) start a `dataSync` foreground service with an ongoing
  notification, keeping Rust sockets alive when the app is backgrounded or the
  screen turns off.

## Chat rooms

- Devices using the same room name can exchange text messages and files.
- Room history is stored locally (`room_messages.json`) with unread counts on
  the home screen and an online members list in the chat page.
- Deletions and clearing sync to online members through `K_ROOM_DELETE`
  (`room_delete` capability); tombstones prevent late events from resurrecting
  messages.
- **Offline delivery:** pending room files and texts are persisted in
  `room_outbox.json` and `room_text_outbox.json`, retried per target member with
  resume support, and restored automatically after disconnect or restart.
  Receivers dedupe texts by message ID.
- Export the room history to a text file or clear it from the chat menu.

## Isolated LocalSend compatibility mode

- **Separate page:** opened from the desktop sidebar or mobile top bar. It runs
  a dedicated Rust runtime, sockets and state that are completely independent
  from Shuttle's own discovery, peers, chat rooms, history and settings.
- **Stops with the page:** closing the page cancels the LocalSend tasks, stops
  the HTTPS server and UDP discovery, aborts active transfers, deletes partial
  temp files and releases the ports. Nothing LocalSend-related remains active
  or listening after the page is closed.
- **Protocol compatibility (basic file transfer):** implements the LocalSend
  v2 basics so Shuttle can exchange files with LocalSend devices when needed:
  - HTTPS on port `53317` with a persistent self-signed certificate stored in
    `data_dir/localsend_compat` and its uppercase SHA-256 fingerprint;
  - mTLS client certificates for talking to LocalSend servers, server
    certificate pinning when a peer fingerprint is known;
  - UDP multicast announcements on `224.0.0.167:53317` with HTTP
    `POST /api/localsend/v2/register` discovery (legacy UDP reply fallback);
  - `GET /api/localsend/v2/info`, `POST /api/localsend/v2/register`,
    `POST /api/localsend/v2/prepare-upload`, `POST /api/localsend/v2/upload`
    and `POST /api/localsend/v2/cancel`;
  - parallel uploads (up to 4 files at once) with 1 MiB streaming buffers,
    accept/decline prompt for incoming requests, optional SHA-256 checksum
    verification, manual add-by-address and safe unique file names.
- **Scope:** only basic file transfer is implemented in this isolated mode
  (no chats, folders, PIN, download API or WebRTC). If the official LocalSend
  app is already using port `53317` on the same device, opening this page shows
  a bind error instead of interfering with it.

## Security and transport encryption

- New builds advertise the optional `e2ee` capability and perform an ephemeral
  X25519 key exchange inside the plaintext `K_HELLO` / `K_HELLO_ACK` handshake.
- Both sides derive independent HKDF-SHA256 keys per direction and per
  connection (control plus each data connection) and encrypt all subsequent
  frames and chunks with AES-256-GCM using per-key sequence nonces.
- Peers that do not advertise `e2ee` (including legacy builds) keep using the
  plaintext baseline protocol, preserving compatibility.
- **Draft caveat:** this protects against passive eavesdropping only; peer
  identity is not yet authenticated against an active man-in-the-middle attack.
  Future work will bind identity verification to pairing fingerprints.

## Cross-platform UX

- Flutter UI for macOS, Windows, Linux, Android and iOS targets; Android APK is
  built for `arm64-v8a`.
- **Responsive layout:** phones use compact top-bar actions and bottom
  navigation, while tablets and desktop windows switch to a persistent sidebar
  with a multi-column device grid, centered content widths, dialog-style
  settings/peer pickers, and width-bounded chat bubbles and composer.
- **Drag-and-drop staging area:** drop files (and folders on desktop) anywhere
  in the window on macOS, Windows, Linux and Android (split-screen drag from
  file managers) to add them to the staging area on the Devices page; they can
  also be picked from this device. Staged items show live sizes, can be removed or cleared,
  and are only sent after choosing an online device or the chat room. On
  Android dropped `content://` URIs are copied into the app cache while the
  drag permission is valid and cleaned up when removed or cleared.
- **About dialog:** accessible from Settings and the sidebar, showing the app
  icon, name, version/build, description, GitHub repository link
  (`https://github.com/whynbnb/shuttle`), GPLv3 license link, tech stack and
  credits, with copy-link support.
- UI language follows System / 中文 / English.
- Sensible device naming on Android via a native method channel, with a
  loopback-name repair fallback in Dart and hostnames on desktop.
- Manual peer entry, QR pairing, Settings for download folder, room, scan mode,
  language, auto-accept, trusted devices, receive rules and parallel connections.
