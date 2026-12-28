# bao_proto

Canonical Protocol v3 (`baocode/v3`) Protobuf schema definitions for BaoCode.

The full wire-format, Zstd dictionary, QUIC priority scheduling, handshake,
coexistence, Mesh security, and `NetBench` specification lives in
[`docs/protocol-v3.md`](../../docs/protocol-v3.md).

## Schema Layout

```text
proto/baocode/v3/
  envelope.proto       # StreamKind, QuicPriority, compression/dict flags, SyncStreamScope, 9B micro Ping/Pong, Cancel, Ack, FrameEnvelope, ErrorCode
  handshake.proto      # SyncHello (4 KiB budget) / SyncHelloAck, CapabilityBit indices, ClientProfile, HostRunState, dual-ALPN state machine
  catalog.proto        # (epoch, catalog_seq) delta log, ETag-separated static objects, Sliding Sync viewport
  session.proto        # Opaque ChunkMeta.chunk_hash sync, stable item_id deltas, FrameEnvelope.client_op_id outbox, #520 FWW/max-watermark
  blob.proto           # Content-addressed BlobRef, BlobStreamOpen (oneof), ServerUploadHeader, RemoteBlobHeader, CAS auth/isolation
  orchestrator.proto   # #1785 event-sourced OrchestratorEvent (oneof), ephemeral presence, controlled RPCs
  mesh.proto           # #1130 SignedEnvelope, RosterEvent DAG, SAS, Rendezvous (PAKE/Argon2id), ApprovalTicket, AuthGuard scopes
  remote_broker.proto  # #1130 / #1732 RemoteOpenSession, 3-tier cache, offline bundle, RawTunnelOpen (oneof), structural single-hop SSH jump
```

## Validation

Verify syntax and imports with `protoc`:

```bash
protoc -I packages/bao_proto/proto \
  --descriptor_set_out=/tmp/baocode_v3.pb \
  --include_imports \
  packages/bao_proto/proto/baocode/v3/*.proto
```

## Evolution Rules

1. Keep all `.proto` files in `proto3` syntax under `package baocode.v3;`.
2. Every enum starts with `<ENUM>_UNSPECIFIED = 0;`, with a narrow exemption
   for fixed-width wire-mapped enums whose zero value carries wire meaning:
   `CompressionCodec` (2-bit `0b00 = RAW`), `FrameFlagBits` (8-bit wire bitmask
   `0x00 = NONE`), and `DictionaryId` (8-bit ID `0x00 = NONE`).
3. Use non-negative logical enum values only (map transport-specific signed
   integers such as QUIC `set_priority` in code and docs).
4. Express bitmasks as bit-index enums (`1..63`) shifted into `uint64` masks.
5. Never reuse or renumber deleted field numbers; mark them `reserved`.
6. All wall-clock timestamps use UTC Unix epoch milliseconds (`int64 *_ms`);
   monotonic RTT probes use microseconds (`uint64 *_us`).
7. Never embed private repository URLs, internal paths, or client-specific class
   names inside this public package.
