# Shutter Cross-Version Compatibility Specification (Draft, Not Frozen)

**English** | [简体中文](COMPATIBILITY.zh-CN.md)

See also: [Features](FEATURES.md) · [Architecture](ARCHITECTURE.md) · [Development](DEVELOPMENT.md)

> **Current status: DRAFT / NOT FROZEN.**
>
> Shutter is still pre-1.0, and the protocol and compatibility baseline are
> **not frozen yet**. Until a formal compatibility baseline version is declared
> (planned around 1.0.0, subject to the actual release), wire fields, frame
> formats, chunking strategies and handshakes may still change, and
> compatibility with earlier development builds is not promised.
>
> This document acts as the design and implementation groundwork for the
> compatibility framework: the code is already organized around these rules
> (capability negotiation, tolerant decoding, baseline tests) so the transition
> to a frozen baseline will be smooth. **Until the baseline is formally frozen
> and enabled, the clauses below are not binding compatibility commitments.**

This document describes compatibility rules for Shutter's network protocol and
local persistence. A compatibility baseline will be frozen when the baseline is
formally enabled; every later release must then follow these rules.

---

## 1. Core goals (effective after freeze)

1. **Baseline transfer always works:** once peers can discover each other,
   discovery and file/folder transfer at the frozen baseline must succeed, even
   if one side lacks optional features such as text, chat rooms or deletion
   sync.
2. **Optional features are negotiated:** additional features are negotiated via
   `capabilities`; unsupported features are skipped or reported with a clear
   error, and must never block baseline file transfer.
3. **Forward and backward compatibility:** older versions receiving data from
   newer versions must not crash and must ignore unknown fields; newer versions
   meeting older peers degrade gracefully to baseline capabilities.
4. **Stable baseline after freeze:** after freezing, baseline frame formats,
   field semantics and chunking algorithms must not change; changes go through
   the protocol upgrade process. Before the freeze, changes are allowed as long
   as this document and tests are updated accordingly.

---

## 2. Version numbers and change rules

### 2.1 Two version numbers

| Version | Location | Meaning |
| --- | --- | --- |
| Application version | `pubspec.yaml`, `rust/shuttle_core/Cargo.toml` | User-facing release version, evolves independently |
| Protocol version | `protocol::VERSION` (discovery field `v`, `Endpoint.version`, `shuttle_version()`'s `protocol`) | Wire protocol identifier; currently draft value `1`, not frozen |

The protocol version is an **integer** and does not represent the number of
application features. After freezing, all application versions sharing the same
protocol version (even with different feature sets) must interoperate.
Before freezing, the protocol version merely identifies the current development
protocol.

### 2.2 Changes that can keep protocol v1 after freeze

After freezing, these changes **do not require a protocol version bump**, but
must still satisfy sections 3 and 4:

- Adding optional JSON fields (must have defaults; old peers ignore unknown
  fields).
- Adding capability identifiers (new strings in `capabilities`), enabled only
  when both sides advertise support.
- Adding frame types (must use a new `u8` kind number and be sent only to peers
  advertising the corresponding capability).
- Local strings, UI and local configuration changes.
- Bug fixes that do not affect wire format or semantics.

### 2.3 Changes that require a protocol version bump after freeze

Before the freeze, changes are unrestricted. After the freeze, only breaking
changes that **cannot** preserve compatibility through optional fields or
capability negotiation may bump the major protocol version (`VERSION = 2`), for
example:

- Changing the type, name or semantics of an existing field.
- Changing the frame header format, chunk size (`CHUNK_SIZE = 4 MiB`) or hash
  algorithm.
- Changing the order or meaning of existing frames in the handshake.

Post-freeze upgrade requirements:

- New versions must **keep both protocol v1 and v2 send/receive paths** (at
  least covering baseline file/folder transfer).
- Path selection uses `version` negotiation; connections must never be rejected
  solely because `version` differs.
- Removing v1 support requires at least one formal release cycle of deprecation
  notice and must be recorded in this document.
- Deprecated frame kinds and field names must not be reused.

---

## 3. Wire protocol draft (Protocol v1, not frozen)

> The following describes the current implementation as a potential future
> baseline. Changes before freezing must update this document and the
> compatibility tests.

### 3.1 Frame format

TCP control/data connections use a 5-byte frame header:

```
byte 0      : kind (u8)
byte 1..4   : payload length, u32 big-endian
byte 5..    : payload (JSON or raw binary)
```

- Maximum frame length: `MAX_FRAME = 64 MiB`.
- Receivers apply tighter per-phase ingress budgets to avoid allocating large
  buffers from untrusted headers: handshake/data hello 64 KiB, chunk header
  16 KiB, text frame 8 MiB, room-delete 64 KiB, manifest/need 16 MiB. Manifests
  are also bounded to 100,000 files and 16 TiB total; endpoint metadata,
  capabilities, addresses and connection/transfer counts are bounded as well.
- Fixed data chunk size: `CHUNK_SIZE = 4 MiB`; each chunk is written in order.
- Assigned frame kind constants (must not be renumbered):
  `K_HELLO=1`, `K_HELLO_ACK=2`, `K_MANIFEST=3`, `K_NEED=4`, `K_COMPLETE=5`,
  `K_DONE=6`, `K_ERROR=7`, `K_DATA_HELLO=8`, `K_CHUNK=9`, `K_CHUNK_ACK=10`,
  `K_CANCEL=11`, `K_TEXT=12`, `K_ROOM_DELETE=13`.
- New frame kinds are appended starting from 14.

### 3.2 Handshake and transfer flow (draft, locked after freeze)

```
Sender                                Receiver
  TCP connect
  -- K_HELLO (Endpoint JSON) ------->
                                        register peer
  <----- K_HELLO_ACK (Endpoint) ------
  -- K_MANIFEST / K_TEXT / K_ROOM_DELETE -->
  <----- K_NEED (for file) -----------  (or K_DONE for text/delete)
  [data connections: K_DATA_HELLO, K_CHUNK + raw bytes, K_CHUNK_ACK ...]
  -- K_COMPLETE ---------------------->
  <----- K_DONE ----------------------
```

Baseline file transfer fields (locked after freeze):

- `Endpoint`: `device_id`, `device_name`, `platform`, `version`, `tcp_port`,
  `discovery_port`, `room`, `capabilities`, `addresses` (optional, default
  `[]`), `pub_key` (optional, default `""`; carries the ephemeral X25519 public
  key as hex only in `K_HELLO`/`K_HELLO_ACK` when E2EE is used; empty in
  discovery packets)
- `Manifest`: `transfer_id`, `files[]`, `root_name`, `room`, `room_msg_id`
- `FileMeta`: `id`, `name`, `rel`, `size`, `mtime`, `quick`
- `Need`: `transfer_id`, `ranges[]`, `existing[]`
- `Range`: `file`, `offset`, `len`
- `DataHello`: `transfer_id`, `index`
- `ChunkHead`: `transfer_id`, `file`, `offset`, `len`, `hash`
- `ChunkAck`: `ok`, `err`
- `Complete`: `transfer_id`
- `Done`: `ok`, `err`
- `ErrorMsg`: `code`, `message`
- `TextMessage`: `id`, `text`, `room`
- `RoomDelete`: `room`, `id`

### 3.3 Tolerant JSON decoding rules (mandatory after freeze)

It is recommended to follow these rules now; after freezing, all wire JSON
structs (announcements, handshakes, manifests, texts, deletions, etc.) must
comply:

1. **Never use** `serde(deny_unknown_fields)`; unknown fields must be ignored.
2. New fields must use `#[serde(default)]` or `#[serde(default = "...")]`, and
   defaults must preserve old behavior; missing fields must not cause parse
   failure (except required baseline fields).
3. Do not rename fields, change field types or change existing field semantics;
   do not remove required fields that older versions still send.
4. Parse failures must produce a clear error response (for example `K_ERROR`)
   and must never panic or crash.
5. An empty or missing `capabilities` means a **baseline peer**: only discovery
   and file/folder transfer are guaranteed; do not send optional feature frames
   to it.

### 3.4 Discovery protocol

UDP discovery packets use JSON `Announce`:

```json
{
  "t": "announce",
  "v": 1,
  "id": "device-id",
  "name": "Device",
  "platform": "linux",
  "tcp_port": 53319,
  "discovery_port": 53318,
  "reply": false,
  "room": "shuttle",
  "capabilities": ["folder", "resume", "text", "room", "room_files", "room_delete", "e2ee"],
  "addresses": ["192.168.1.5", "10.0.0.5"]
}
```

- Required fields: `t`, `id`.
- Missing fields take defaults: `v=VERSION`, `room="shuttle"`,
  `discovery_port=53318`, `capabilities=[]`, `addresses=[]`.
- Unknown fields / unknown `t` types are ignored and must not interrupt the
  discovery loop.
- `addresses` lists all usable local addresses of the sender (multi-NIC,
  multi-IP, IPv6). Receivers sanitize them (dedupe; drop loopback, multicast,
  broadcast, unspecified and unscoped IPv6 link-local addresses; cap the count)
  and merge them with the packet's source address. Old peers missing this field
  continue using the source address, and must not clear other remembered
  addresses; new peers receiving a non-empty `addresses` replace stale addresses
  with that complete list and retain the source address.
- Discovery probes unicast each remembered device at every known address
  (IPv4/IPv6/ scoped IPv6 link-local) and its own `discovery_port`.
- `Endpoint.addresses` in `K_HELLO`/`K_HELLO_ACK` has the same meaning as in
  announcements, used to complete the multi-IP address list after handshake.
- Remembered devices in `peers.json` also follow tolerant JSON rules; new fields
  have defaults.
- Discovery packets do not carry `pub_key`. When encryption is needed,
  `K_HELLO`/`K_HELLO_ACK` first complete capability negotiation and ephemeral
  public-key exchange in plaintext. If both sides advertise `e2ee` and the keys
  are valid, the next control frames and all frames after `K_DATA_HELLO` on
  data connections use AES-256-GCM record encryption. If either side lacks
  `e2ee`, plaintext is kept. The current draft encryption does not authenticate
  peer identity (does not defend against active MITM); this may later be bound
  to pairing fingerprints.

---

## 4. Capability negotiation

### 4.1 Current capability table

| Capability | Meaning | Behavior when missing |
| --- | --- | --- |
| (none) | Discovery + file/folder transfer baseline | Always available; no capability flag needed |
| `folder` | Folder relative-path transfer | Still transfers using baseline `rel` paths |
| `resume` | Chunk-level resumable transfer | Receiver does its best with baseline; does not affect whether transfer works |
| `text` | Text/clipboard message `K_TEXT` | Do not send `K_TEXT`; return explicit error "peer does not support text messages" |
| `room` | Chat room membership/history metadata | Files still transfer via baseline; room history is not shown |
| `room_files` | Reliable chat room file delivery | Still usable as ordinary file transfer |
| `room_delete` | `K_ROOM_DELETE` deletion sync | Skip that peer; do not report transfer failure |
| `e2ee` | X25519 + HKDF-SHA256 + AES-256-GCM encryption of all control/data connections after handshake | Fall back to plaintext baseline; transfer unaffected |

### 4.2 Rules (mandatory after freeze)

It is recommended to follow these rules now; they become mandatory after
freezing:

1. Check the peer's `capabilities` (`supports_capability`) before sending
   optional feature frames.
2. When a peer lacks a capability: file/folder transfer must continue; optional
   features may be skipped or return a clear error, and must not disconnect the
   connection or fail baseline transfer.
3. Receivers must accept and ignore unknown capability strings; capability lists
   must be sanitized (drop empty entries, dedupe, each entry ≤64 bytes, at most
   64 entries).
4. Capability lists come from both discovery packets and `K_HELLO`; both must be
   parsed and exposed in `PeerInfo.capabilities`.
5. The server stays tolerant when handling frames: even if a peer did not
   advertise a capability, known old frames (e.g. `K_TEXT`) are still handled
   correctly; unknown frames return `K_ERROR` instead of crashing.

---

## 5. Local persistence compatibility

These files must remain readable across version upgrades, with safe fallback if
corrupt or missing:

- `peers.json`, `manual_peers.json`, `room_outbox.json`,
  `room_text_outbox.json`, `resume/*.json` (Rust core)
- `room_messages.json`, `transfers_history.json`, SharedPreferences settings
  (Flutter)

Requirements:

- New JSON fields must have defaults; old files missing new fields load with
  defaults.
- Writing back after reading old files preserves compatible field semantics; a
  new version must not make baseline data unreadable by old versions.
- Ignore unknown fields; if unparseable, ignore that file/record and keep
  starting up without crashing.
- New fields in local event JSON (Rust → Dart FFI) must be tolerated by Dart
  `fromJson` when missing or unknown (currently implemented this way).
- The C ABI only expands incrementally: do not remove or rename existing
  exported functions; `shuttle_version()` keeps `version` and `protocol` (may
  add `min_protocol`, `capabilities`).

---

## 6. Test requirements (before every release after freeze)

> At the current stage these tests verify that the compatibility framework
> itself works. Before freezing, baseline test fixtures may be updated along
> with protocol changes; after freezing, old baseline fixtures must not be
> modified, only new fixtures appended.

1. `cargo test --manifest-path rust/shuttle_core/Cargo.toml`
   - includes protocol baseline tolerant JSON decoding tests (`protocol.rs`
     `tests`);
   - includes an integration test where a legacy baseline peer (no
     `capabilities`, with unknown fields) completes a file transfer
     (`legacy_baseline_peer_can_send_file_without_capabilities` in
     `server.rs`);
   - includes a test that a future protocol version peer is not rejected
     (`future_protocol_version_peer_is_accepted`).
2. `dart run tool/e2e.dart`: two-core discovery + file/folder/text/chat
   room/delete sync end-to-end pass.
3. `dart run tool/e2e_reconnect.dart`: after both sides are killed mid-transfer,
   persistent outbox and receiver chunk bitmap resume with byte-for-byte
   integrity.
4. `flutter test`: model parsing tests for old JSON (missing
   `capabilities`/`version`) and unknown fields pass.
5. `flutter analyze` reports no errors or warnings.

### Change checklist (confirm item by item before committing after freeze)

- [ ] Did you change the name/type/semantics of an existing wire field, frame
      kind or chunk size? If so, stop and follow the protocol upgrade process.
- [ ] Do new JSON fields have defaults? Will old peers ignore unknown fields?
- [ ] Does the new feature declare a capability flag and enable it only when
      both sides support it?
- [ ] When the peer lacks the new capability or has an empty capability list,
      does baseline file transfer still succeed?
- [ ] Are old local persistence files still readable? Does parse failure fall
      back safely?
- [ ] Were compatibility tests added/updated and all commands in section 6 run
      successfully?
- [ ] Was this document updated (new capabilities, protocol changes,
      deprecation plans)?

---

## 7. Maintainer quick reference

- Protocol constants, structs and tolerant decoding:
  `rust/shuttle_core/src/protocol.rs`
- Discovery capability exchange and remembered devices:
  `rust/shuttle_core/src/discovery.rs`
- Handshake/capability sanitization/compatibility integration tests:
  `rust/shuttle_core/src/server.rs`
- Sender capability gating: `rust/shuttle_core/src/sender.rs`
- Peer capability snapshot: `rust/shuttle_core/src/state.rs` (`PeerInfo`)
- Dart tolerant model parsing: `lib/bridge/models.dart`
- Transport crypto: `rust/shuttle_core/src/crypto.rs`
