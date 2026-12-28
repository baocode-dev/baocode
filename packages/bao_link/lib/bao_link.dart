/// BaoCode's link between a desktop and its paired phones: pairing by QR
/// code or from those nearby, connections by device key (iroh: direct or
/// through a relay, end-to-end encrypted), and the requests over them.
/// Pure Dart: the network itself is in `bao_link_io.dart`.
library;

export 'src/bots.dart';
export 'src/connection.dart';
export 'src/discovery.dart';
export 'src/groups.dart';
export 'src/identity.dart';
export 'src/mesh/mesh_node.dart';
export 'src/node.dart';
export 'src/pairing.dart';
export 'src/peer.dart';
export 'src/protocol.dart';
export 'src/public_address.dart';
export 'src/relay_directory.dart';
export 'src/relays.dart';
export 'src/session_mirror.dart';
export 'src/v3/iroh_v3_transport.dart';
