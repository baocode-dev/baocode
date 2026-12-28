/// Canonical Protocol v3 (`baocode/v3`) Protobuf bindings and wire helpers.
///
/// This package has zero Flutter dependencies so `bao_link`, `bao_remote`,
/// desktop, and mobile targets can all import it directly.
library;

export 'package:fixnum/fixnum.dart' show Int64;

export 'src/crypto_helpers.dart';
export 'src/generated/baocode/v3/blob.pb.dart';
export 'src/generated/baocode/v3/catalog.pb.dart';
export 'src/generated/baocode/v3/envelope.pb.dart';
export 'src/generated/baocode/v3/handshake.pb.dart';
export 'src/generated/baocode/v3/mesh.pb.dart';
export 'src/generated/baocode/v3/orchestrator.pb.dart';
export 'src/generated/baocode/v3/remote_broker.pb.dart';
export 'src/generated/baocode/v3/session.pb.dart';
export 'src/wire.dart';
