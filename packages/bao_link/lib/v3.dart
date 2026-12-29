/// Pure-Dart Protocol v3 (`baocode/v3`) multi-stream wire session engine.
///
/// Exports transport abstractions, 6-kind `StreamKind` routing with 4-level
/// QUIC priorities, `SyncHello` 4 KiB budget trimming, authoritative TLS 0-RTT
/// handshake guards, dual-ALPN downgrade negotiation, 9-byte micro `PING`/`PONG`
/// RTT tracking, first-class `Cancel`, and the multi-stream [V3Peer] engine.
library;

export 'src/v3/iroh_v3_transport.dart';
export 'src/v3/v3_handshake.dart';
export 'src/v3/v3_peer.dart';
export 'src/v3/v3_router.dart';
export 'src/v3/v3_screen_media.dart';
export 'src/v3/v3_transport.dart';
