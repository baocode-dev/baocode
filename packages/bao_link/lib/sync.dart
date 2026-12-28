/// Host-authoritative incremental sync engine (`SyncHub`) for BaoCode Protocol
/// v3: `(epoch, catalogSeq)` catalog deltas with Sliding Sync and ETag
/// separation, immutable chunk + stable-`itemId` session streaming with
/// RTT-adaptive coalescing, persistent idempotency and `#520` conflict
/// convergence, and `#1785` event-sourced Orchestrator board streaming.
///
/// Pure Dart with zero Flutter or native dependencies.
library;

export 'src/sync/catalog_sync.dart';
export 'src/sync/idempotency_conflict.dart';
export 'src/sync/session_sync.dart';
export 'src/sync/sync_hub.dart';
