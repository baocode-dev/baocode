# BaoCode Protocol v3 (`baocode/v3`) Engineering Specification

> **Status**: Draft specification for M1–M4 implementation
> **ALPN**: `baocode/v3` (coexists with legacy `baocode/link/2`)
> **Schema package**: [`packages/bao_proto/proto/baocode/v3/`](../packages/bao_proto/proto/baocode/v3/)

---

## 1. Goals & Finalized Architecture Decisions

Protocol v3 (`baocode/v3`) replaces the JSON + raw DEFLATE single-control-stream design (`baocode/link/2`) to solve weak-network slowness, slow cold-start/foreground resume, and to provide the unified transport, identity, and remote-host foundation for desktop-to-desktop direct links (`#1130`) and related work (`#1711`, `#1471`, `#1572`, `#1785`, `#1732`, `#1658`, `#1278`, `#520`, `#1563/#1539`, `#1760/#1773`).

Finalized engineering decisions:

- **Business payload serialization**: **Protobuf v3 + Zstd (with pre-trained dictionary `dict_v1`)** — removes JSON key repetition and Base64 `+33%` inflation while providing strict cross-package schema evolution.
- **Relay evolution**: **Multi-region relays with Ed25519-signed dynamic directory** (`active` / `draining` / `retired`), plus **UDP/QUIC Datagram relay** (RFC 9298 MASQUE-style) in M3 to eliminate TCP-over-TCP collapse under loss, keeping WSS 443 solely as restricted-network fallback.
- **Windowless host daemon model (`#1130`)**: Phase 1 reuses existing OS menu bar / system tray keep-alive (window hidden, rendering paused, host node kept alive); Phase 2 extracts a standalone headless daemon `baocode-hostd` (< 30 MiB RSS, shared `EndpointId` via local IPC so GUI restarts never drop active remote sessions).
- **Single transport, parallel services, pure-Dart remote server**: Each host runs **one** `IrohEndpoint` listening on `["baocode/v3", "baocode/link/2"]`. Mobile sync, Orchestrator boards, Blob CAS, media streams, and `#1130` remote host brokerage share one QUIC connection separated by `StreamKind`. The remote `baocode-server` binary stays **pure Dart with zero native FFI** so all 7 target platforms keep single-file AOT compilation and plain-SSH compatibility.

### 1.1 Four-Layer Stack

```mermaid
flowchart LR
  subgraph L1["L1 Transport & Wire"]
    Net["Direct UDP / Proxy CONNECT / Multi-Region Relay + UDP Relay"]
    Quic["QUIC/noq: AdaptiveController (CUBIC/BBR3) + 0-RTT + Path Failover"]
    Wire["StreamKind Prefix + 6B Header + Zstd Dict + 4-Level Priority"]
  end

  subgraph L2["L2 Identity & Mesh Security (#1130)"]
    Mesh["Ed25519 Symmetric Peer + Signed Roster Log + SAS + AuthGuard"]
  end

  subgraph L3["L3 Parallel Services (Single QUIC Connection)"]
    Sync["Sync & Orchestrator (#1785 / #520)"]
    Blob["Content-Addressed Blob CAS"]
    Media["Remote Screen (FrameAck Loop)"]
    Broker["RemoteHostBroker (#1130 / #1732)"]
  end

  subgraph L4["L4 Application & Storage"]
    Client["Mobile / Desktop Client (SQLite WAL + CAS LRU)"]
    Host["Desktop Shared SyncHub"]
    Server["Pure-Dart baocode-server (0 FFI)"]
  end

  Net --> Quic --> Wire --> Mesh
  Mesh --> Sync
  Mesh --> Blob
  Mesh --> Media
  Mesh --> Broker
  Sync --> Client
  Sync --> Host
  Blob --> Client
  Blob --> Host
  Broker --> Server
```

---

## 2. Wire Format & Bit Layouts

Every QUIC stream opened under ALPN `baocode/v3` begins with a **1-byte `StreamKind` prefix** written by the initiator before any frame header or raw byte stream.

### 2.1 Stream Prefix Byte (`StreamKind`)

```text
 0               1
 0 1 2 3 4 5 6 7
+-+-+-+-+-+-+-+-+
|  stream_kind  |  0x01=Control, 0x02=Push, 0x03=Rpc,
+-+-+-+-+-+-+-+-+  0x04=Blob, 0x05=RawTunnel, 0x06=Media
```

Values map 1:1 to `baocode.v3.StreamKind` in [`envelope.proto`](../packages/bao_proto/proto/baocode/v3/envelope.proto).

### 2.2 Standard Framed Header (6 Bytes)

Used on `Control`, `Push`, `Rpc`, and header legs of `Blob` / `RawTunnel` / `Media`:

```text
 0                   1                   2                   3
 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                        body_len (u32 BE)                      |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|     flags     |    dict_id    |         body bytes ...        |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
```

- `body_len` (`u32` big-endian): Byte length of `body` on the wire (after compression). Hard limits:
  - `STREAM_KIND_CONTROL`: **4,096 bytes** (4 KiB max encoded payload; oversized sends fail immediately with `ERROR_CODE_FRAME_TOO_LARGE` so control traffic can never head-of-line block).
  - All other framed streams: **32 MiB** protocol ceiling (typical RPC/push frames are 200 B – 32 KiB; large binaries must move to `STREAM_KIND_BLOB`).
- `flags` (`u8`): Bitfield matching `FrameFlagBits` in `envelope.proto`:

| Bits | Mask | Name | Semantics |
|---|---|---|---|
| `0..1` | `0x03` | `CODEC` | `00` = `RAW`, `01` = `ZSTD` (no dict), `10` = `ZSTD_DICT` (uses `dict_id`), `11` = reserved (reject with `ERROR_CODE_UNSUPPORTED_CODEC`) |
| `2` | `0x04` | `RAW_PAYLOAD` | Body is raw binary bytes instead of a serialized `FrameEnvelope` (blob chunk legs, media fast path) |
| `3` | `0x08` | `IDEMPOTENT` | Safe for QUIC 0-RTT early data and automatic reconnect replay |
| `4` | `0x10` | `END_OF_STREAM` | Logical end-of-stream marker when a stream carries multiple RPC exchanges |
| `5` | `0x20` | `MICRO_CONTROL` | Micro Ping/Pong control bypass on `STREAM_KIND_CONTROL` (see Section 2.3) |
| `6..7` | `0xC0` | `RESERVED` | Must be `0` on send |

- `dict_id` (`u8`): `0` when `CODEC != ZSTD_DICT`. When `CODEC == ZSTD_DICT`, identifies the pre-trained Zstd dictionary (`1` = `dict_v1`). `1..239` are release-versioned static dictionaries; `240..255` are reserved for session-scoped tests.

### 2.3 Micro Control `PING` / `PONG` Fast Path

To replace heavyweight `state` probes that falsely triggered reconnect storms on weak links, `baocode/v3` sends fixed micro control frames on `STREAM_KIND_CONTROL` (P0 `+100`) with `FRAME_FLAG_MICRO_CONTROL` (`0x20`) set:

```text
 0                   1                   2                   3
 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                     body_len = 9 (0x00000009)                 |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
| flags = 0x20  | dict_id = 0x00|  msg_type     | monotonic_us  |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+               +
|                    monotonic_us (u64 BE, 8 bytes)             |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
| (last byte)   |
+-+-+-+-+-+-+-+-+
```

- `msg_type`: `0x01` = `PING`, `0x02` = `PONG` (compact 9-byte body carrying the 8-byte `u64_be monotonic_us` timestamp; an 8-byte headerless variant with `body_len = 8` may be used only inside `FrameEnvelope` when `Ping`/`Pong` is already tagged by protobuf `oneof`).
- The responder echoes `monotonic_us` verbatim with zero heap allocation or protobuf decoding.
- Adaptive probe timeout: **`max(3000 ms, 3 * srtt)`** (with exponential safety margin on high jitter), eliminating false disconnects on 300–800 ms RTT links.

### 2.4 `STREAM_KIND_RAW_TUNNEL` Opening & Framing

Used by `RemoteHostBroker` (`#1130`) for PTYs, LSP/Agent/Plugin processes, and 1:1 bidirectional TCP port forwarding:

```text
Client -> Host:  [0x05][6B header + RawPtyHeader | RawProcHeader | RawTunnelHeader]
Host   -> Client: [6B header + RawTunnelAck]   (or error & reset)
Thereafter:
  - RawTunnel (TCP): 0-byte framing overhead; pure raw TCP bytes mapped directly to QUIC FIN/RESET.
  - RawPty:          [u8 pty_tag][u32_be len][bytes] (0x01=data, 0x02=resize/PtyControlFrame, 0x03=signal, 0x04=exit).
  - RawProc:         [u8 fd_tag][u32_be len][bytes]  (0x01=stdout, 0x02=stderr, 0x03=stdin, 0x04=exit).
```

This eliminates the `+33%` Base64 expansion, JSON-RPC envelope overhead, and global pause windows (8 MiB TCP / 32 MiB process) of legacy single-stream bridging.

### 2.5 `STREAM_KIND_BLOB` Layout

```text
Get:  [0x04][6B header + BlobGetRequest]
      <- [6B header + BlobGetHeader]
      <- [6B header (RAW_PAYLOAD=1, codec=RAW|ZSTD|ZSTD_PATCH) + chunk] ... [FIN]

Put:  [0x04][6B header + BlobPutHeader]
      -> [6B header (RAW_PAYLOAD=1, codec=RAW|ZSTD|ZSTD_PATCH) + chunk] ... [FIN]
      <- [6B header + BlobPutAck]
```

Recommended chunk size adapts to path RTT/throughput: **64–128 KiB** on constrained/high-latency links (fast progress, granular resume, quick cancellation) and **512 KiB–1 MiB** on clean LAN links.

---

## 3. Zstd Pre-Trained Dictionary Specification

Standard stateless DEFLATE skips payloads under 1 KiB, leaving streaming deltas, RPC headers, and catalog summaries (150 B – 2 KiB) completely uncompressed. Replacing `flate2` with `zstd` (level 1–3) plus a versioned pre-trained dictionary reduces small-frame payloads by **50%–70%** and speeds up larger text frames by **3x–5x**.

### 3.1 Compression Policy

| Payload Class | Codec Flag | Threshold | Execution Thread |
|---|---|---|---|
| Control Ping/Pong, Ack, Cancel, frames `< 256 B` | `RAW` (`00`) | `< 256 B` | Async IO thread |
| Structured v3 Protobuf frames `256 B .. 16 KiB` | `ZSTD_DICT` (`10`) | `>= 256 B` (keep only if saved `>= 16 B`) | Async IO thread |
| Large text/diff/file-walk frames `> 16 KiB` | `ZSTD` (`01`) or `ZSTD_DICT` (`10`) | `>= 256 B` (keep only if saved `>= 16 B`) | Offloaded to `spawn_blocking` when `> 32 KiB` |
| Already-compressed media (JPEG, WebP, PNG, MP4, H.264, ZIP, GZ, ZST) | `RAW` (`00`) | Always skip | Zero-copy passthrough |

### 3.2 `dict_v1` Corpus Collection & Training

- **Target dictionary size**: **32 KiB** minimum, **64 KiB** maximum (`--maxdict=32768` recommended baseline for mobile binary size and instant warm-up).
- **Corpus composition** (minimum 1,000 representative samples, total 5–20 MiB raw serialized Protobuf v3 payloads):
  - 30% streaming assistant markdown deltas & tool-call summaries (`SessionEvent`)
  - 25% code diffs, file paths, and compiler/test output previews (`CodeDiffBody`, `ToolCallBody`)
  - 20% catalog deltas & session/project/bot/group summaries (`CatalogDelta`, `SlidingSyncWindow`)
  - 15% RPC envelopes (`SyncHello`, `SyncHelloAck`, `SessionSyncRequest/Response`, `BoardDelta`)
  - 10% `RemoteHostBroker` metadata headers & error messages
- **Sanitization rule (mandatory)**: All training corpora must come strictly from synthetic generators or scrubbed public fixtures — **zero** user prompts, credentials, tokens, private URLs, or personal paths may ever enter a shipped dictionary.
- **Reproducible training command**:
  ```bash
  zstd --train --maxdict=32768 -o dict_v1.bin ./corpus/v3_samples/*
  shasum -a 256 dict_v1.bin > dict_v1.sha256
  ```
- **Target validation gate**: `dict_v1` must achieve at least **2.5x** compression ratio across held-out 256 B – 2 KiB sample buckets before freezing.

### 3.3 Versioning, Integrity & Hot Fallback

- Dictionaries are immutable once released under a `DictionaryId` (`DICTIONARY_ID_V1 = 1`). Never mutate the bytes behind an existing ID.
- Both peers exchange `supported_dicts` and `active_dict_sha256` inside `SyncHello` / `SyncHelloAck`.
- **Mismatch / unknown ID handling**:
  - If a peer advertises a `DictionaryId` the receiver lacks, the connection negotiates the highest shared ID or `DICTIONARY_ID_NONE` (falling back cleanly to stateless `COMPRESSION_CODEC_ZSTD`).
  - If `active_dict_sha256` mismatches for the same `dict_id` (e.g., corrupted local cache), receivers emit `ERROR_CODE_UNKNOWN_DICT_ID` on the control stream and disable `ZSTD_DICT` for that connection until updated.
- **Hot updates**: Future dictionaries (`dict_v2`, etc.) are distributed out-of-band as normal releases or fetched as verified CAS blobs (`blob.get` with `expected_sha256`), then activated on subsequent connections without breaking older peers holding only `dict_v1`.

---

## 4. Four-Level QUIC Priority Scheduling & Backpressure

The Rust transport layer exposes `open_uni`/`accept_uni`, `SendStream::set_priority(i32)`, and **byte-bounded send queues** (replacing unbounded `mpsc::unbounded_channel` queues so slow links propagate authentic backpressure upstream).

| Tier | QUIC Priority | Stream Kinds & Traffic | Max Frame | Queue Watermark | Backpressure Policy |
|---|---|---|---|---|---|
| **P0** | `+100` (`CRITICAL`) | `Control`: `SyncHello`/`Ack`, 8B `Ping`/`Pong`, `Cancel`, `Ack`, `Stop`, approval decisions, `PolicyChangedEvent`; Screen **input control** stream | **4 KiB** | 64 KiB | Never blocked by lower tiers; reject oversized frames immediately |
| **P1** | `+50` (`HIGH`) | `Push`: active session deltas, catalog deltas, board events & presence; `Rpc`: `open`/`earlier`/`state_delta`; `#1130` `RawPty` | 1 MiB (chunked) | 256 KiB / stream | Adaptive coalescing by RTT (LAN ~50 ms, weak link `>300 ms` RTT widens to 150–250 ms) |
| **P2** | `0` (`NORMAL`) | `Rpc`: `files`/`read`/`git`/search; `#1130` `RawProc` (LSP/Agent/Plugin) & `RawTunnel` (TCP port forwards) | 4 MiB | 512 KiB / stream | Native QUIC flow control; `Cancel` + stream reset aborts immediately |
| **P3** | `-50` (`LOW`) | `Blob`: images, avatars, icons, large diffs/outputs, `baocode-server` binary uploads; `Media`: remote screen **video** frames | 1 MiB chunk | 1 MiB / stream | `Blob`: resumable `.part.<hex>` + SHA-256; `Media`: `FrameAck` closed-loop AIMD + 2-frame decoder bound + backoff IDR |

Transport tuning invariants accompanying priority scheduling:
- **`AdaptiveController`**: Selects **CUBIC** when `min_rtt < 12 ms` and loss `< 0.2%` (preserving full LAN throughput ≥ 270 Mbps), and smoothly switches to **BBR3** (preserving `cwnd`) when `min_rtt >= 15 ms` or loss `>= 0.3%` (preventing loss collapse: ≥ 30 Mbps at 80 ms / 1% loss).
- `initial_window` raised to 32–48 KiB, `initial_rtt` lowered to 120 ms, `AckFrequencyConfig` enabled.
- `max_concurrent_bidi_streams` raised from 100 to **512–1024** to support simultaneous PTYs, LSPs, and TCP port forwards.
- Worker pool scaled to hardware (mobile 2–4, desktop 4–8 Tokio workers).

---

## 5. End-to-End Sequence Diagrams

### 5.1 Cold Start (0-RTT & 1-RTT Merged `SyncHello`)

Local SQLite WAL metadata renders immediately (< 100 ms TTFP) with zero network dependency while `IrohEndpoint` binds concurrently.

```mermaid
sequenceDiagram
  autonumber
  participant UI as Client UI & SQLite WAL
  participant Net as Client IrohEndpoint
  participant Host as Host IrohEndpoint / SyncHub

  Note over UI,Net: Parallel critical path (0 ms network block)
  UI->>UI: Read lightweight meta (<50 KiB) & render cached screen (<100 ms)
  Net->>Net: Load cached home relay + persisted TLS 0-RTT ticket
  Net->>Host: QUIC ClientHello (ALPN: baocode/v3) + optional 0-RTT SyncHello (idempotent)
  Note right of Net: SyncHello carries: capabilities, dict_v1 hash,<br/>(catalog_epoch, catalog_seq), ETagCursor,<br/>active session known_chunk_hashes + tail_seq, read_only=true

  alt 0-RTT accepted (resumed paired peer)
    Host-->>Net: ServerHello + Frame 1: SyncHelloAck (<3 KiB, early_data_accepted=true)
  else Fresh 1-RTT or retry_1rtt
    Host-->>Net: ServerHello (1-RTT TLS 1.3 mutual Ed25519)
    Net->>Host: SyncHello (STREAM_KIND_CONTROL, P0)
    Host-->>Net: Frame 1: SyncHelloAck (<3 KiB)
  end

  Net->>UI: Transition to ONLINE immediately on SyncHelloAck
  Host-->>Net: Frame 2 (P1 Push/Rpc): CatalogDelta (or SlidingSyncWindow) + SessionSyncResponse
  Note right of Host: Unmatched chunks & active tail only;<br/>no inline base64 images, no CLI spawn when read_only=true

  opt Missing thumbnail/image/overflow blobs
    Net->>Host: BlobGetRequest (variant=THUMB, P3 STREAM_KIND_BLOB)
    Host-->>Net: BlobGetHeader + raw WebP/JPEG chunks -> local CAS LRU
  end
```

### 5.2 Foreground Resume & Network Switch

```mermaid
sequenceDiagram
  autonumber
  participant Client as Mobile / Desktop Client
  participant Transport as bao_iroh Transport
  participant Host as Host SyncHub

  Client->>Transport: App resumed / OS network change detected
  Transport->>Transport: force_network_change() (even if IP unchanged)
  Transport->>Host: 9-byte Micro PING (P0 STREAM_KIND_CONTROL, monotonic_us)

  alt Connection alive (RTT within max(3000 ms, 3 * srtt))
    Host-->>Transport: 9-byte Micro PONG (echo monotonic_us)
    Transport->>Client: Update srtt, mark live (0 reconnect, 0 state dump!)
    Client->>Host: AwayStateUpdate(away=false, client_catalog_seq)
    Host-->>Client: Incremental CatalogDelta / SessionEvent since dirty rev
  else Probe timeout or blackhole path (2-3 PTOs w/o ACK)
    Transport->>Host: PathSelector switches off TUN/dead direct path to relay (<3-5 s)
    Note over Transport: Concurrent new-before-close rebind (eliminates 4 s serial teardown)
    Transport->>Host: Reconnect via 0-RTT + merged SyncHello (1 RTT recovery)
  end
```

### 5.3 `#1130` `RemoteOpenSession` & Raw Stream Multiplexing

```mermaid
sequenceDiagram
  autonumber
  participant A as Desktop A (RemoteHostRegistry)
  participant Broker as Host B RemoteHostBroker
  participant Server as Host B baocode-server (Pure Dart)

  A->>Broker: RemoteOpenSessionRequest (version, expected_sha256, session_id, prefer_raw_mux)
  Broker->>Broker: AuthGuard checks capability "remote.host"

  alt L1 CACHE_HIT (99% of reconnects)
    Broker->>Server: Reuse/start ~/.baocode-server/<version>/ (0 bytes uploaded)
  else L2 LOCAL_HARDLINK (same build already installed on B)
    Broker->>Broker: Hard-link local build into cache (0 bytes transferred)
  else L3 NEED_UPLOAD
    Broker-->>A: ready=false, cache_tier=NEED_UPLOAD, partial_offset, existing_versions
    A->>Broker: STREAM_KIND_BLOB (P3): ServerUploadHeader (zst | gz | zst_patch) + raw chunks
    Broker->>Broker: Resume from offset, verify target SHA-256, chmod 0755, atomic rename
  end

  Broker->>Server: Start/attach daemon (P0: loopback TCP | P1: --mux-port)
  Broker-->>A: RemoteOpenSessionResponse (ready=true, RemoteHello, caps)

  par Concurrent isolated QUIC streams
    A->>Broker: P1 STREAM_KIND_RAW_TUNNEL (RawPtyHeader) <-> raw PTY bytes
  and
    A->>Broker: P2 STREAM_KIND_RAW_TUNNEL (RawProcHeader) <-> [1B fd][len][bytes]
  and
    A->>Broker: P2 STREAM_KIND_RAW_TUNNEL (RawTunnelHeader) <-> raw TCP bytes
  and
    A->>Broker: P3 STREAM_KIND_BLOB (RemoteBlobHeader) <-> resumable file transfer
  end
```

---

## 6. Sync, Consistency & Idempotency Contract

1. **ETag-separated static dictionaries**: `ModelChoiceCatalog`, `BotPersonaCatalog`, `GroupRulesCatalog`, `ProjectIconCatalog`, and `ExtensionCatalog` are completely removed from hot `state` / `open` responses and cached independently by ETag.
2. **Catalog `(epoch, catalog_seq)` delta stream**: Host maintains a persistent `epoch` (stable across normal restarts) and a ring buffer of `CatalogOp` entries (≥ 5,000 ops). When a client's cursor expires or on cold pair, **Sliding Sync** serves only the top-20 active/unread/running sessions first and paginates older ranges lazily.
3. **Immutable chunk caching + `BlobRef` offloading**:
   - All images, tool/terminal outputs `> 4 KiB`, diffs `> 80 lines`, deep sub-agent trees, avatars, icons, and group images are replaced with ~120 B `BlobRef(sha256, size, mime, width, height, thumb, preview)`.
   - Finalized session history is sealed into immutable `SessionChunk(chunk_id, start_seq, end_seq, chunk_hash)`. Because canonical items reference only `BlobRef`, client disk cache limits **never mutate chunk contents or break chunk hash matching**.
   - Active streaming uses stable `(item_id, delta_seq, field, append_utf8)` deltas (`ItemTextDelta` / `ItemPatch`), eliminating fragile array-index resync loops.
   - `read_only=true` opens must **not** eagerly spawn agent CLI processes, and hosts wait for initial history replay before returning `SessionSyncResponse`.
4. **End-to-end persistent idempotency**: Every client mutation carries a 16-byte **UUIDv7 `client_op_id`** persisted in the client's local SQLite `outbox` before transmission. The host persists `(peer_id, client_op_id) -> OpReceipt` in SQLite and echoes `client_op_id` inside resulting items/group messages/board events for exact reconciliation.
5. **Multi-client conflict convergence (`#520`)**:
   - Appends (messages, queue items, board posts): host-authoritative monotonic `seq`.
   - Approvals (`InteractionAnswerRequest`): **First-Writer-Wins**; late responders receive `ERROR_CODE_ALREADY_RESOLVED` carrying the winning resolution.
   - Config/pin/rename/queue edits: CAS via `expected_rev` (returns `ERROR_CODE_REVISION_CONFLICT` on mismatch).
   - Read progress (`ReadWatermarkUpdate`): always converges via **`max(seq)`**.
   - Remote co-editing on Host B: `RemoteSessionLock` puts the local viewer in read-only spectator mode with live tailing and warns before dual-writing.
6. **Orchestrator board sync (`#1785`)**: Reuses the exact same `(epoch, since_seq)` engine (`BoardSubscribeRequest` / `BoardDelta`) with non-persisted ephemeral `MemberPresence` frames and UUIDv7 idempotent `BoardPostRequest` / `BoardControlRequest`.

---

## 7. Coexistence with `baocode/link/2` & Relay Evolution

### 7.1 Dual-ALPN Downgrade State Machine

```mermaid
stateDiagram-v2
  [*] --> Negotiating: Dialer offers [baocode/v3, baocode/link/2]
  Negotiating --> ActiveV3: ALPN = baocode/v3
  Negotiating --> FallbackV2: Peer supports only baocode/link/2 (1-RTT fallback, cache TTL)
  Negotiating --> Incompatible: Neither ALPN accepted / below min floor
  ActiveV3 --> FallbackV2: Unrecoverable v3 framing mismatch (rare, cached)
  ActiveV3 --> [*]: Graceful close / revoke
  FallbackV2 --> [*]: Graceful close / revoke
  Incompatible --> [*]: Close & prompt upgrade
```

| Client Version | Host Version | Negotiated ALPN | Behavior |
|---|---|---|---|
| v3 | v3 | `baocode/v3` | Full v3 Protobuf + Zstd dict + 4-level priority + Mesh + RemoteHostBroker |
| v3 | v2 | `baocode/link/2` | Transparent downgrade; v3-only features gracefully gated off |
| v2 | v3 | `baocode/link/2` | Served by frozen compatibility adapter; zero forced upgrade |
| v2 | v2 | `baocode/link/2` | Unchanged legacy behavior |

**Deprecation gates for `baocode/link/2`**: Retire the v2 compatibility path only after at least **2 stable releases** with dual-end v3 telemetry showing ≥ 95% of active connections negotiating `baocode/v3`, zero unresolved v3 `resync` regressions, and verified NetBench SLO compliance.

### 7.2 Relay Evolution Summary

- **P0 immediate wins**: System `proxy_url` + `NO_PROXY` passthrough with direct 150 ms head-start + HTTP CONNECT / SOCKS5 racing (`#1471`); filter `utun/tun/wintun` and `198.18.0.0/15` plus custom `PathSelector` fast failover (`#1572`); kernel `fq + bbr`, `tcp_slow_start_after_idle=0`, `tcp_notsent_lowat=131072`; TLS session ticket persistence; persisted `last_good_home_relay`.
- **P1/M3 pipeline & UDP/QUIC Datagram relay**: Split relay read/write loops with batched flush, CoDel drop instead of 2 s hard disconnect, 10 ms rate-limiter buckets with tiered limits, graceful `Restarting` frame; add **UDP/QUIC Datagram relay** (RFC 9298 MASQUE-style) for symmetric-NAT UDP-reachable paths so loss recovery stays inside end-to-end QUIC; WSS 443 remains as firewall fallback.
- **P2 multi-region dynamic directory**: 3–4 regional nodes distributed via an Ed25519-signed configuration endpoint tagging nodes `active` / `draining` / `retired`.

---

## 8. Security Redlines & `#1130` Mesh Governance

### 8.1 Mandatory P0 Security Fixes

1. **Dual-end explicit approval on every pairing path**: QR, invite link, LAN discovery, and 8-char code all require explicit approval by the receiving host (or a paired `admin` mobile). Silent QR auto-approval is prohibited.
2. **DoS-resistant pending queue**: Replace single-slot pending state with a bounded queue (cap 8, per-`EndpointId` rate limit, priority slot for valid one-time `pair_token`). Unauthenticated connections time out after **5 s** and never register persistent `hold_open` hole-punch retries until authenticated.
3. **Strict filesystem scoping**: Arbitrary host path access is disabled by default (`files.project` scopes strictly inside registered project roots; `files.host` requires separate high-risk explicit authorization).
4. **Complete revocation & unpair cleanup**: Self-unpair and host revocation stop active screen streams, flush revocation frames before closing sockets, and terminate all bound raw/agent/tunnel streams within milliseconds.
5. **Private key protection**: Atomic `0600` creation on Unix; DPAPI / user-restricted ACL on Windows.
6. **Symmetric SAS & advert identity**: Key LAN discovery by unique `advert.id` (never display name). Derive 6-digit SAS symmetrically from lexicographically sorted public keys and nonces:
   ```text
   pk_low, pk_high       = sort_lex(pk_a, pk_b)
   nonce_low, nonce_high = sort_lex(nonce_a, nonce_b)
   digest                = SHA256("baocode-sas-v3" || pk_low || pk_high || nonce_low || nonce_high)
   sas_code              = format("%03u-%03u", u24(digest[0..3]) % 1000, u24(digest[3..6]) % 1000)
   ```

### 8.2 Decentralized Mesh Group & `AuthGuard`

- **Dual-dial glare tie-breaking**: When peers A and B dial simultaneously, the outbound connection whose initiator has the lexicographically lower `device_id` wins; the loser receives `SYNC_HELLO_STATUS_GLARE_CLOSED` and closes cleanly.
- **4 pairing paths**: (1) LAN mDNS `_baocode._tcp` (`v=3, k=<pub>, r=<role>, p=<0|1>, g=<groupHash8>`), (2) remote 8-char Crockford Base32 short code via relay ephemeral in-memory `POST/GET /v1/rendezvous` (XChaCha20-Poly1305 AEAD with `HKDF("enc"||code)`, TTL 5 min, single-use, 3-error burn — relay cannot read or forge keys), (3) phone-assisted QR delegation (`MEMBER_ADD`), (4) `baocode://pair` invite link.
- **Signed causal Roster log**: Ed25519-signed DAG (`GROUP_CREATE`, `MEMBER_ADD`, `MEMBER_REVOKE`, self-signed `MEMBER_UPDATE_ROUTES`). Enforces **Revoke-Wins** tombstones, `admin` vs `member` governance (`headless_daemon` defaults to `member`), and **`CONFLICT_HOLD`** on concurrent mutual admin revocations.
- **Authoritative local `AuthGuard` (`state/mesh_policy.json`)**: Every RPC and stream open is checked locally against granted scopes (`session.read`, `session.interact`, `files.project`, `files.host`, `remote.host`, `remote.host.readonly`, `remote.local_tools`, `remote.ssh_jump`, `agent.cross_invoke`, `bot.mesh`, `screen.view`, `screen.control`, `secrets.sync`, `group.admin`).
  - **`remote.ssh_jump` hard invariant**: `max_hops = 1` enforced on the wire and in host code; requests with `hop_count > 1` or targeting another BaoCode peer are rejected with `ERROR_CODE_HOP_LIMIT_EXCEEDED`.
  - **Progressive escalation**: Unauthorized calls return `ERROR_CODE_PERMISSION_REQUIRED`, triggering `CapabilityRequest` → local dialog or remote mobile `ApprovalTicket` → immediate `PolicyChangedEvent`.
- **Host runtime modes**: `online_interactive`, `online_headless` (Phase 1 tray/menu bar keep-alive; Phase 2 `baocode-hostd`), `sleeping` (via signed `GoingOfflineNotice`), and `offline`.

---

## 9. `NetBench` Weak-Network Benchmark & SLO Gates

`NetBench` reproduces real-world impaired networks across two tiers (following the existing median + `baseline.json` + `--check` regression gate pattern):

1. **Cross-platform userspace harness (`ImpairedUdpProxy`)**: Rootless UDP proxy fixture usable in `dart test` on macOS, Windows, and Linux. Injects fixed delay, normal jitter, independent or Gilbert-Elliott burst loss, token-bucket bandwidth cap, MTU limits, blackhole outages, and NAT port/IP remapping.
2. **Linux CI kernel-level harness**: Extends `relay/tests/nat/run.sh` (5 `ip netns` namespaces + live `baocode-relay`) with `tc qdisc netem` (`delay 250ms 40ms distribution normal loss 2%`) and `tbf rate 1mbit`.

### 9.1 Reference Network Profiles

- **LAN**: 5 ms RTT, 0% loss, uncapped bandwidth
- **Typical Mobile**: 80 ms RTT ± 15 ms jitter, 0.5% loss, 10 Mbps cap
- **Harsh Weak Network**: 500 ms RTT ± 80 ms jitter, 2% loss, 1 Mbps cap

### 9.2 Six Mandatory Scenarios

Each run executes 3 iterations, records P50/P95 into `netbench_summary.json`, and checks against `baseline.json`:

1. `cold_start_cached`: Warm SQLite cache + 0-RTT/1-RTT reconnect + catalog delta.
2. `cold_start_fresh`: Fresh sync with 50 sessions + 200 items including images and large stdout.
3. `resume_network_switch`: 30 s blackhole followed by source IP/port change (WiFi ↔ cellular).
4. `session_switch_burst`: Rapid alternation between cached and uncached sessions.
5. `hol_isolation`: 5 control RPCs/s executed concurrently against a 10 MiB blob download.
6. `flaky_loss_reconnect`: 5% packet loss + intermittent drops verifying zero lost/duplicated ops and minimal `resync`.

### 9.3 Acceptance SLI / SLO Gates (Harsh Weak Network, P95)

| SLI Metric | Baseline Estimate (v2) | Target SLO (v3 P95) | Primary Mechanism |
|---|---|---|---|
| Cold-start local first screen (TTFP) | 0.5–1.5 s | **< 100 ms** | SQLite WAL lightweight meta, 0 network block |
| Cold-start online incremental sync (TTFS) | 4.5–12.5 s+ | **< 1.2 s** | 0-RTT/1-RTT `SyncHello` + delta sync |
| Background-to-foreground resume | 2–12 s | **< 1.0 s** | 9B `PING` + dynamic timeout + `force_network_change` |
| Session switch (cached / cold viewport) | 1–5 s / 3–10 s | **< 50 ms / < 700 ms (≤ 1 RTT)** | Immutable chunk cache + `BlobRef` skeleton |
| Mixed-scenario effective byte savings | 1.0x | **≥ 70% reduction** | `BlobRef` + chunk dedup + Protobuf + `dict_v1` |
| HOL isolation (control latency during 5 MB download) | seconds to timeout | **< 1.5 × RTT** | 4-level QUIC stream priority + raw stream split |
| Lossy direct throughput (50 Mbps, 80 ms, 1% loss) | 1.5 Mbps | **≥ 30 Mbps (LAN ≥ 270 Mbps)** | `AdaptiveController` (CUBIC + BBR3) |
| Desktop UI main-thread sync cost | tens–hundreds ms spikes | **< 4 ms / frame** | Async IO + Rust compression offload |

### 9.4 Four Required Telemetry Additions

1. Frame-level raw vs wire byte counts, codec, `dict_id`, and encode/decode timing (`FrameStats`).
2. QUIC `Connection::stats()` export (loss count, retransmits, `cwnd`, path switch latency, 0-RTT hit rate).
3. Host-side `SyncHub` / `RemoteHostBroker` timing histograms (`server_hello_us`, `server_sync_us`, `broker_open_us`).
4. Client sync efficiency counters (`resync` count/reason, chunk hash hit rate, duplicate bytes saved, `attempt_id` correlation).

---

## 10. Protobuf Schema Index & Evolution Rules

| File | Responsibility |
|---|---|
| [`envelope.proto`](../packages/bao_proto/proto/baocode/v3/envelope.proto) | `StreamKind`, `QuicPriority`, `CompressionCodec`, `FrameFlagBits`, `DictionaryId`, `ErrorCode`, `Ping`/`Pong`, `Cancel`, `Ack`, `FrameEnvelope`, `FrameStats` |
| [`handshake.proto`](../packages/bao_proto/proto/baocode/v3/handshake.proto) | `AlpnProtocol`, `AlpnDowngradeState`, `ClientProfile`, `HostRunState`, `CapabilityBit`, `SyncHello`/`SyncHelloAck`, `RelayHint`, `EtagCursor`, `ActiveChunkCursor`, `AwayStateUpdate` |
| [`catalog.proto`](../packages/bao_proto/proto/baocode/v3/catalog.proto) | `(epoch, catalog_seq)` `CatalogOp`/`CatalogDelta`, ETag-separated catalogs (`ModelChoiceCatalog`, `BotPersonaCatalog`, `GroupRulesCatalog`, `ProjectIconCatalog`, `ExtensionCatalog`), `SlidingSyncRequest`/`Window`, `GroupOpenRequest`/`Response` |
| [`session.proto`](../packages/bao_proto/proto/baocode/v3/session.proto) | Immutable `SessionChunk`/`ChunkMeta`, `SessionSyncRequest`/`Response`, `ItemTextDelta`/`ItemPatch`/`TruncateEvent`, `OutboxEntry`/`OpReceipt` (UUIDv7), `#520` `InteractionAnswerRequest`/`Resolution` (FWW) & `SessionConfigPatch` (CAS) |
| [`blob.proto`](../packages/bao_proto/proto/baocode/v3/blob.proto) | `BlobRef`, `BlobVariant`, `BlobPool`, `BlobCompression`, `BlobStatRequest`/`Response`, `BlobGetRequest`/`Header`, `BlobPutHeader`/`Ack` |
| [`orchestrator.proto`](../packages/bao_proto/proto/baocode/v3/orchestrator.proto) | `#1785` `OrchestratorEvent`, `MemberPresence`, `BoardSubscribeRequest`/`BoardDelta`, `BoardPostRequest`, `BoardControlRequest`/`Response` |
| [`mesh.proto`](../packages/bao_proto/proto/baocode/v3/mesh.proto) | `#1130` `DeviceRecord`, `GovernanceRole`, `RosterEvent` DAG, `SasChallenge`, `RendezvousOffer`/`Envelope`, `ApprovalTicket`, `PresenceBeacon`, `GoingOfflineNotice`, `CapabilityGrant`/`Policy`/`Request`/`Decision`, `PolicyChangedEvent` |
| [`remote_broker.proto`](../packages/bao_proto/proto/baocode/v3/remote_broker.proto) | `#1130`/`#1732` `RemoteOpenSessionRequest`/`Response`, `ServerCacheTier`, `ServerUploadHeader`, `OfflineBundleManifest`, `RawPtyHeader`/`PtyControlFrame`, `RawProcHeader`, `RawTunnelHeader`/`Ack`, `RemoteBlobHeader`, `RemoteSessionLock`, `SshJumpRequest`/`Response` |

### Evolution Rules

- Use `proto3` syntax under `package baocode.v3;`; keep imports rooted at `packages/bao_proto/proto`.
- Every enum starts with `<ENUM>_UNSPECIFIED = 0;`.
- Never reuse or renumber removed field tags; always add `reserved` declarations.
- Wall-clock timestamps use UTC Unix epoch milliseconds (`int64 *_ms`); monotonic probes and server timings use microseconds (`uint64 *_us` / `uint32 *_us`).
- Validate every schema edit with `protoc --descriptor_set_out=... --include_imports` prior to merge.
