# bao_proto

Canonical Protocol v3 (`baocode/v3`) Protobuf schema definitions for BaoCode.

The full wire-format, Zstd dictionary, QUIC priority scheduling, handshake,
coexistence, Mesh security, and `NetBench` specification lives in
[`docs/protocol-v3.md`](../../docs/protocol-v3.md).

## Schema Layout

```text
proto/baocode/v3/
  envelope.proto       # StreamKind, QuicPriority, compression/dict flags, Ping/Pong, Cancel, Ack, FrameEnvelope, ErrorCode
  handshake.proto      # SyncHello / SyncHelloAck (0-RTT & 1-RTT), capabilities, ClientProfile, dual-ALPN state machine
  catalog.proto        # (epoch, catalog_seq) delta log, ETag-separated static objects, Sliding Sync viewport
  session.proto        # Immutable Chunk sync, stable item_id deltas, UUIDv7 outbox, #520 FWW/max-watermark convergence
  blob.proto           # Content-addressed BlobRef, BlobStat / BlobGet / BlobPut (resumable + zstd_patch)
  orchestrator.proto   # #1785 event-sourced board delta stream, ephemeral presence, controlled RPCs
  mesh.proto           # #1130 symmetric DeviceRecord, signed causal Roster log, SAS, Rendezvous, AuthGuard scopes
  remote_broker.proto  # #1130 / #1732 RemoteHostBroker, 3-tier server cache, offline bundle, Raw PTY/Proc/TCP headers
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
2. Every enum starts with `<ENUM>_UNSPECIFIED = 0;`.
3. Never reuse or renumber deleted field numbers; mark them `reserved`.
4. All wall-clock timestamps use UTC Unix epoch milliseconds (`int64 *_ms`);
   monotonic RTT probes use microseconds (`uint64 *_us`).
5. Never embed private repository URLs, internal paths, or client-specific class
   names inside this public package.
