<!-- SPDX-License-Identifier: LicenseRef-MITNC-1.0 -->
<!-- Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync -->

# ScratchSync v1 Protocol Specification (`SSY1`)

**Version**: `1.0.0`
**Implementation**: `Core/scratchbuf-sync` (Pure Rust `#![forbid(unsafe_code)]` protocol engine + C ABI)
**Governing Standards**: Noise Protocol Framework Rev. 34, RFC 7748 (X25519), RFC 8439 (ChaCha20-Poly1305), RFC 7693 (BLAKE2s-256), FIPS 180-4 (SHA-256), RFC 4648 §5 (Base64url), RFC 3986 (URI), RFC 6762 / 6763 (mDNS / DNS-SD), ISO/IEC 18004 (QR Code).

---

## 1. Cryptographic Identity & Key Derivation

- **Static Identity Keypair**: Per-device X25519 keypair generated via OS CSPRNG (`snow::Builder::generate_keypair`). All-zero private or public keys are rejected (`SyncError::WeakKey`).
- **Peer Identifier (`peer_id`)**:
  ```text
  peer_id = hex_lower(BLAKE2s-256("SSY1-PEERID-v1" || static_pk)[0..16])
  ```
  Produces 32 lowercase hexadecimal characters (128 bits of collision resistance).
- **Zeroization**: All secret keys (`SecretKey32`), pre-shared keys (`Psk32`), and pairing nonces (`Nonce32`) implement `Zeroize` + `ZeroizeOnDrop` and redact `Debug` output.

---

## 2. QR Pairing Handshake (`Noise_XXpsk3_25519_ChaChaPoly_BLAKE2s`)

- **Prologue**: `"ScratchSync-v1-pair"`
- **PSK Slot**: `3` (`XXpsk3`, ephemeral 32-byte `qr_psk` embedded in QR URI).
- **Lifetime & Lockout**: Strict monotonic TTL of `120` seconds (`PAIRING_TTL_SECS`) and maximum `3` failed verification/decryption attempts (`PAIRING_MAX_FAILURES`).
- **Pairing URI Format**:
  ```text
  scratchsync://pair/v1?pk=<b64url_32>&psk=<b64url_32>&name=<pct_utf8>&ep=<csv>&ble=<hint>&exp=<unix_u64>
  ```
  - `pk` and `psk`: Unpadded RFC 4648 §5 Base64url (exactly 43 chars, canonical zero trailing bits, non-zero).
  - `name`: `1..=64` UTF-8 bytes, no ASCII control characters.
  - `ep`: Optional comma-separated list of up to `16` LAN endpoints (`ip:port` or `[ipv6]:port`).
  - `ble`: Optional BLE advertisement / L2CAP PSM hint (`<= 64` bytes).
  - `exp`: Positive Unix timestamp.
  - Maximum URI length: `1024` bytes. Encoded at QR ECC Level Medium (`QrCodeEcc::Medium`).

### Pairing Transcript & MITM Defense
1. **Msg 1 (`-> e`)**: Initiator (QR scanner) sends empty handshake payload.
2. **Msg 2 (`<- e, ee, s, es`)**: Responder (QR displayer) sends empty handshake payload.
   - **Immediate QR Pinning Check**: Before writing Msg 3, Initiator MUST verify `ct_eq_32(remote_static, expected_qr_pk)` in constant time. Any mismatch aborts immediately (`SyncError::CryptoFailure`) without ever revealing Initiator's static key or mixing `qr_psk`.
3. **Msg 3 (`-> s, se, psk`)**: Initiator completes handshake with empty payload; Responder verifies `remote_static` is non-zero and not equal to `local_pk` (reflection defense).
4. **Nonce Exchange (`MsgType::PairNonce = 0x01`)**: Over encrypted `SSY1` transport frames, both sides exchange 32-byte CSPRNG nonces `R_i` (initiator) and `R_r` (responder).
5. **6-Word Short Authentication String (SAS, 66 bits)**:
   ```text
   sas_digest = BLAKE2s-256("SSY1-SAS-v1" || handshake_hash || pk_initiator || pk_responder)
   ```
   Extract 6 consecutive big-endian 11-bit indices (`0..2048`) into the embedded unambiguous 2048-word vocabulary (unique 4-character prefix per word). Identical on both devices regardless of role.
6. **Mutual Confirmation (`MsgType::PairConfirm = 0x02`)**:
   ```text
   confirm_tag = BLAKE2s-256("SSY1-CONFIRM-v1" || handshake_hash || R_i || R_r)
   ```
   After user visual verification of the 6 SAS words, each side transmits `PairConfirm` and verifies the peer's tag in constant time.
7. **Pairwise Session PSK Derivation**:
   ```text
   session_psk = BLAKE2s-256("SSY1-PSK-v1" || handshake_hash || qr_psk || R_i || R_r)
   ```
   Distinct from `qr_psk`; internal ephemeral pairing secrets are zeroized immediately upon `finalize_credentials()`.

---

## 3. Recurring Sync Handshake (`Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s`)

- **Prologue**: `"ScratchSync-v1-sync"`
- **PSK Slot**: `2` (`IKpsk2`, long-lived pairwise `session_psk`).
- **Zero 0-RTT Data**: Both Msg 1 (`-> e, es, s, ss`) and Msg 2 (`<- e, ee, se, psk`) MUST carry empty (`0`-byte) payloads. Any non-empty handshake payload is rejected with `SyncError::CryptoFailure`.
- **Deferred Responder Lookup & Reflection Defense**:
  1. Responder reads Msg 1, extracts initiator static public key `rs`.
  2. Responder rejects all-zero `rs`, reflection (`ct_eq_32(rs, local_pk)`), and unknown/revoked peers with the exact same uniform error (`SyncError::CryptoFailure`) — preventing peer-enumeration oracles.
  3. For authorized peers, Responder calls `set_psk(2, &peer_psk)` and emits Msg 2.
  4. **Mandatory `Hello` Gate (Replay Defense)**: Responder MUST NOT transmit any state, metadata, or encrypted frame until it decrypts Initiator's first transport frame (`seq == 0`, `MsgType::Hello = 0x10`), proving live possession of the handshake-derived transport keys and neutralizing replayed IK Msg 1 packets.
- **Simultaneous-Dial Tie-Breaker**: When two peers dial each other simultaneously, keep the outbound socket iff `local_peer_id > remote_peer_id` (lexicographical ASCII comparison).

---

## 4. Wire Framing, `SSY1` Header & Rekeying

### Outer Transport Frame (TCP / BLE L2CAP CoC)
```text
[u16_be len][noise_bytes]
```
- Handshake frames: `1 <= len <= 2048` bytes.
- Transport frames: `17 <= len <= 65535` bytes (single reusable 64 KiB frame buffer).

### Inner `SSY1` Plaintext Frame (20-byte header)
```text
Offset  Size  Field
0       4     magic      = "SSY1" (0x53 0x53 0x59 0x31)
4       1     ver        = 1
5       1     msg_type   (see table below)
6       2     flags      (u16_be)
8       8     seq        (u64_be, strictly monotonic per direction starting at 0)
16      4     len        (u32_be; MUST satisfy len + 20 == plaintext.len())
20      len   payload
```

| Code | `MsgType` | Purpose |
| :--- | :--- | :--- |
| `0x01` | `PairNonce` | 32-byte CSPRNG pairing nonce (`R_i` / `R_r`) |
| `0x02` | `PairConfirm` | 32-byte mutual SAS confirmation tag |
| `0x10` | `Hello` | Mandatory first sync transport frame (seq 0) |
| `0x11` | `SyncOffer` | Version vector + recent ancestor hashes |
| `0x12` | `SyncRequest` | Request buffer / missing attachments |
| `0x13` | `SyncBuffer` | UTF-8 scratch buffer transfer |
| `0x14` | `WantAttach` | Request content-addressed attachment |
| `0x15` | `AttachChunk` | Attachment payload chunk |
| `0x16` | `AttachDone` | Attachment completion + SHA-256 verification |
| `0x17` | `SyncAck` | Applied sync state acknowledgement |
| `0x20` | `Rekey` | Synchronized Noise cipher key rotation marker |
| `0x21` | `Bye` | Clean session termination |

### Synchronized Rekeying & Hard Resource Caps
- **Rekey Threshold**: Mandatory `MsgType::Rekey` + `rekey_outgoing()` every `16 MiB` (`16,777,216` bytes) OR `4,096` outgoing frames (Noise §4.2 / §11.3). Receiver calls `rekey_incoming()` immediately upon decrypting `MsgType::Rekey`. Attempting to send non-control frames past the threshold fails with `SyncError::RekeyRequired`.
- **Hard Session Cap**: `64 MiB` (`67,108,864` bytes) cumulative bidirectional traffic per Noise session (`SyncError::LimitExceeded` → reconnect with fresh handshake).
- **Content Limits**:
  - `MAX_BUFFER_BYTES = 1 MiB` (`1,048,576`)
  - `MAX_ATTACHMENT_BYTES = 25 MiB` (`26,214,400`)
  - `MAX_ATTACHMENTS_PER_SESSION = 64`
  - `MAX_TOTAL_ATTACHMENT_QUOTA = 256 MiB` (`268,435,456`)
  - `MAX_PEERS = 16`
- **Attachment Filename Validation**: Strictly `^[a-f0-9]{64}(\.[a-z0-9]{1,8})?$` (prevents path traversal, double extensions, uppercase collisions, and control characters).

---

## 5. Discovery & Transport Bindings

### mDNS / DNS-SD (LAN)
- **Service Type**: `_scratchsync._tcp.local.`
- **TXT Records**:
  - `v=1` (protocol version)
  - `id=<32-char lowercase hex peer_id>`
  - `fp=<first 16 hex chars of BLAKE2s-256(static_pk)>`
  - `name=<UTF-8 device display name, <= 64 bytes>`
- **Strict IP Allowlist (`is_allowed_mdns_ip`)**:
  - **Allowed**: RFC 1918 (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`), IPv4 Link-Local (`169.254.0.0/16`), CGNAT / Tailscale (`100.64.0.0/10`), IPv6 ULA (`fc00::/7`), IPv6 Link-Local (`fe80::/10`, optional `%zone`).
  - **Rejected**: Loopback (`127.0.0.0/8`, `::1`), multicast (`224.0.0.0/4`, `ff00::/8`), unspecified (`0.0.0.0`, `::`), broadcast, IPv4-mapped IPv6, and all public/global IPs.

### Bluetooth Low Energy (BLE L2CAP CoC)
- **Primary GATT Service UUID**: `73637261-7463-6862-7566-73796e630001` (`"scratchbufsync\x00\x01"`)
- **L2CAP PSM Characteristic UUID**: `73637261-7463-6862-7566-73796e630002` (read-only `u16_le` dynamic L2CAP LE Credit-Based Channel PSM).
- **Framing**: Identical `[u16_be len][noise_bytes]` framing over the L2CAP CoC byte stream; Noise encryption is mandatory even when BLE link-layer pairing is absent.

---

## 6. Deterministic Version Vector & Symmetric `diff3` Merge

- **Canonical Line Endings**: CRLF (`\r\n`) and CR (`\r`) are normalized to LF (`\n`) before hashing (`state_id = sha256(text)`) and merging.
- **Version Vector**: Bounded (`<= 64` entries) `peer_id -> monotonic u64 counter`. Fast-forward applies whenever one vector strictly dominates the other (`dominates()`).
- **BaseStore (LCA)**: Bounded (`<= 32` snapshots) content-addressed store pinning each peer's `last_synced_sha256` against LRU eviction.
- **Symmetric Line-Level `diff3`**: Concurrent edits with a common LCA are ordered strictly by `(peer_id, state_id)` before running bounded hunk-interval `diff3` (`<= 4M` LCS cells). Non-overlapping edits (including adjacent lines) and identical edits converge byte-identically on every node.
- **Zero-Loss Conflict Resolution**: On true same-line collision or missing LCA, the deterministic winner is chosen strictly by `(vv.sum(), state_id)` with **zero wall-clock dependency**, and the complete losing buffer is returned as `archived_loser_text` tagged with `loser_hash16 = state_id[..16]` so zero bytes are ever lost. Because `VersionVector::merge_max` forms a join-semilattice and tie-breaking is globally total, arbitrary `A <-> B <-> C <-> A` mesh triangles converge byte-identically with zero ping-pong loops.
