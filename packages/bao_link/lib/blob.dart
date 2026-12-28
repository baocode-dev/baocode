/// Standalone Content-Addressed Blob (CAS) storage and resumable transfer
/// engine aligned with `baocode/v3` (`docs/protocol-v3.md` §2.5 & §6.3).
///
/// Exported separately from `bao_link.dart` so callers can adopt the CAS
/// subsystem incrementally without disturbing legacy `baocode/link/2` exports.
library;

export 'src/blob/blob_ref.dart';
export 'src/blob/blob_transfer.dart';
export 'src/blob/cas_blob_store.dart';
export 'src/blob/sha256.dart';
