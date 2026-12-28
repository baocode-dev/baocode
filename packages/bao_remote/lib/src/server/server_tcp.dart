import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../protocol.dart';
import '../rpc/resumable_channel.dart';
import '../rpc/rpc_peer.dart';
import 'remote_server.dart';

/// An accepted TCP socket whose ownership has been transferred from
/// [ServerTcp]'s Base64 JSON-RPC relay to a raw binary mux tunnel, keeping the
/// existing single-subscription [StreamSubscription] alive so no bytes are lost
/// and the underlying [Socket] remains readable.
class ClaimedTcpSocket {
  const ClaimedTcpSocket(this.socket, this.subscription);

  final Socket socket;
  final StreamSubscription<Uint8List> subscription;
}

/// Ports of this machine forwarded to the app's: what connects to one is
/// told to the app ([RemoteProtocol.tcpOpen]), which connects on its side;
/// the bytes go both ways as [RemoteProtocol.tcpData] until either side
/// closes ([RemoteProtocol.tcpClose]). The other way, the app connects to a
/// port here ([RemoteProtocol.tcpConnect]: the server connects for it).
class ServerTcp {
  ServerTcp(this._peer) {
    final handlers = _peer.handlers;
    handlers[RemoteProtocol.tcpListen] = (params, _) async {
      // A port asked for (the user's own forward), else any.
      final port = params is Map ? params['port'] as int? ?? 0 : 0;
      final server = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      final id = ++_nextId;
      _listeners[id] = server;
      server.listen((socket) => _accepted(id, socket), onError: (Object _) {});
      return {'id': id, 'port': server.port};
    };
    handlers[RemoteProtocol.tcpConnect] = (params, _) async {
      final args = paramsOf(params);
      final socket = await Socket.connect(
        args['host'] as String? ?? '127.0.0.1',
        args['port'] as int,
        timeout: const Duration(seconds: 10),
      );
      final conn = ++_nextConnection;
      _connections[conn] = socket;
      _relay(conn, socket);
      return {'conn': conn};
    };
    handlers[RemoteProtocol.tcpUnlisten] = (params, _) async {
      await _listeners.remove(paramsOf(params)['id'])?.close();
      return null;
    };
    _peer.notificationHandlers[RemoteProtocol.tcpData] = (params) {
      final args = paramsOf(params);
      final socket = _connections[args['conn']];
      if (socket == null) return;
      try {
        socket.add(decodeBytes(args['data']));
      } on Object {
        _close(args['conn'] as int, tell: true);
      }
    };
    _peer.notificationHandlers[RemoteProtocol.tcpClose] = (params) =>
        _close(paramsOf(params)['conn'] as int, tell: false);
  }

  /// Backpressure watermarks on [ResumableChannel.unackedLength]: pause TCP
  /// socket reads above [highWatermark] or while unlinked, and resume once
  /// unacked bytes drain to [lowWatermark].
  static const highWatermark = 8 << 20;
  static const lowWatermark = 4 << 20;

  final RpcPeer _peer;
  final Map<int, ServerSocket> _listeners = {};
  final Map<int, Socket> _connections = {};
  final Map<int, int> _connectionListeners = {};
  final Map<int, StreamSubscription<Uint8List>> _subscriptions = {};
  final Map<int, Timer> _pendingClaims = {};
  final Set<int> _paused = {};
  ResumableChannel? _channel;
  bool _muxMode = false;
  int _nextId = 0;
  int _nextConnection = 0;

  /// When enabled (because `ServerMux` is active), accepted sockets wait
  /// briefly in a paused state for `tunnel claim` before falling back to
  /// Base64 JSON-RPC relay, preventing torn byte streams across both paths.
  void setMuxMode(bool enabled) {
    _muxMode = enabled;
  }

  /// Grace window for a mux client to claim an accepted socket before falling
  /// back to JSON-RPC `tcp/data` relay.
  static const muxClaimGrace = Duration(seconds: 5);

  void attachChannel(ResumableChannel channel) {
    _channel?.removeDrainListener(_maybeResume);
    _channel = channel;
    channel.addDrainListener(_maybeResume);
  }

  bool get _shouldPause {
    final channel = _channel;
    if (channel == null) return false;
    return !channel.linked || channel.unackedLength >= highWatermark;
  }

  void _maybeResume() {
    final channel = _channel;
    if (channel == null ||
        !channel.linked ||
        channel.unackedLength > lowWatermark) {
      return;
    }
    for (final conn in [..._paused]) {
      _paused.remove(conn);
      _subscriptions[conn]?.resume();
    }
  }

  /// Transfers ownership of an accepted socket (`connId` on `listenerId`) to
  /// a raw binary mux tunnel, detaching it from Base64 JSON-RPC relay and
  /// global channel backpressure while keeping its existing stream subscription
  /// alive (Dart sockets cannot be re-listened to after `cancel()`).
  /// Returns null if not found or mismatched.
  ClaimedTcpSocket? claimConnection(int listenerId, int connId) {
    if (_connectionListeners[connId] != listenerId) return null;
    _pendingClaims.remove(connId)?.cancel();
    final socket = _connections.remove(connId);
    final subscription = _subscriptions.remove(connId);
    if (socket == null || subscription == null) {
      socket?.destroy();
      if (subscription != null) unawaited(subscription.cancel());
      return null;
    }
    _connectionListeners.remove(connId);
    _paused.remove(connId);
    if (!subscription.isPaused) subscription.pause();
    return ClaimedTcpSocket(socket, subscription);
  }

  void _accepted(int listener, Socket socket) {
    final conn = ++_nextConnection;
    _connections[conn] = socket;
    _connectionListeners[conn] = listener;
    if (_muxMode) {
      _relay(conn, socket, startPaused: true);
      _pendingClaims[conn] = Timer(muxClaimGrace, () {
        _pendingClaims.remove(conn);
        if (_connections.containsKey(conn) && !_shouldPause) {
          _paused.remove(conn);
          _subscriptions[conn]?.resume();
        }
      });
      _peer.notify(RemoteProtocol.tcpOpen, {
        'listener': listener,
        'conn': conn,
        'mux': true,
      });
      return;
    }
    _peer.notify(RemoteProtocol.tcpOpen, {'listener': listener, 'conn': conn});
    _relay(conn, socket);
  }

  /// [socket]'s bytes to the app as [conn]'s, until it closes.
  void _relay(int conn, Socket socket, {bool startPaused = false}) {
    // Reset by the other end: told by listen's onError, not to go unhandled
    // (which would end the server, and with it a session's all).
    unawaited(socket.done.then<void>((_) {}, onError: (Object _) {}));
    late final StreamSubscription<Uint8List> sub;
    sub = socket.listen(
      (data) {
        _peer.notify(RemoteProtocol.tcpData, {
          'conn': conn,
          'data': encodeBytes(data),
        });
        if (_shouldPause && _paused.add(conn)) {
          sub.pause();
        }
      },
      onError: (Object _) => _close(conn, tell: true),
      onDone: () => _close(conn, tell: true),
    );
    _subscriptions[conn] = sub;
    if (startPaused || (_shouldPause && _paused.add(conn))) {
      if (startPaused) {
        sub.pause();
      } else {
        sub.pause();
      }
    }
  }

  void _close(int conn, {required bool tell}) {
    _pendingClaims.remove(conn)?.cancel();
    _paused.remove(conn);
    _connectionListeners.remove(conn);
    unawaited(_subscriptions.remove(conn)?.cancel());
    final socket = _connections.remove(conn);
    if (socket == null) return;
    socket.destroy();
    if (tell) _peer.notify(RemoteProtocol.tcpClose, {'conn': conn});
  }

  Future<void> closeAll() async {
    _channel?.removeDrainListener(_maybeResume);
    _channel = null;
    for (final timer in _pendingClaims.values) {
      timer.cancel();
    }
    _pendingClaims.clear();
    for (final conn in [..._connections.keys]) {
      _close(conn, tell: false);
    }
    final listeners = [..._listeners.values];
    _listeners.clear();
    await Future.wait([for (final server in listeners) server.close()]);
  }
}
