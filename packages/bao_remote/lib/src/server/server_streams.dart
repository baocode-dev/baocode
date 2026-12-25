import 'dart:async';

import '../protocol.dart';
import '../rpc/resumable_channel.dart';
import '../rpc/rpc_error.dart';
import '../rpc/rpc_peer.dart';

/// Buffers watch-stream events while the transport is unlinked or congested so
/// file/git storms never flood [ResumableChannel]'s unacked queue.
abstract interface class StreamCoalescer {
  /// Absorbs [item] into the pending state.
  void add(Object? item);

  /// Emits the coalesced items once delivery resumes, clearing pending state.
  Iterable<Object?> take();
}

/// Coalesces any number of directory-changed notifications into a single `null`.
class FlagStreamCoalescer implements StreamCoalescer {
  bool _dirty = false;

  @override
  void add(Object? item) => _dirty = true;

  @override
  Iterable<Object?> take() {
    if (!_dirty) return const [];
    _dirty = false;
    return const [null];
  }
}

/// Coalesces repository watch paths: deduplicates up to [maxPaths] distinct
/// paths, collapsing past that into a single empty-string full-refresh signal.
class GitWatchCoalescer implements StreamCoalescer {
  GitWatchCoalescer({this.maxPaths = 64});

  final int maxPaths;
  final Set<String> _paths = {};
  bool _overflowed = false;

  @override
  void add(Object? item) {
    if (_overflowed) return;
    if (item is! String || item.isEmpty) {
      _paths.clear();
      _overflowed = true;
      return;
    }
    _paths.add(item);
    if (_paths.length > maxPaths) {
      _paths.clear();
      _overflowed = true;
    }
  }

  @override
  Iterable<Object?> take() {
    if (_overflowed) {
      _overflowed = false;
      return const [''];
    }
    if (_paths.isEmpty) return const [];
    final items = _paths.toList(growable: false);
    _paths.clear();
    return items;
  }
}

/// Coalesces recursive file-tree watch events (`[path, changeIndex]`) by path,
/// keeping the latest change per path up to [maxPaths] distinct entries.
class TreeWatchCoalescer implements StreamCoalescer {
  TreeWatchCoalescer({this.maxPaths = 2048});

  final int maxPaths;
  final Map<String, Object?> _byPath = {};

  @override
  void add(Object? item) {
    if (item case [final String path, final Object? _]) {
      if (_byPath.containsKey(path) || _byPath.length < maxPaths) {
        _byPath[path] = item;
      }
    }
  }

  @override
  Iterable<Object?> take() {
    if (_byPath.isEmpty) return const [];
    final items = _byPath.values.toList(growable: false);
    _byPath.clear();
    return items;
  }
}

/// The streams the server has open for the app: each source's items sent
/// as [RemoteProtocol.streamData], its end as [RemoteProtocol.streamDone]
/// or [RemoteProtocol.streamError]; [RemoteProtocol.streamCancel] stops
/// one early.
class ServerStreams {
  ServerStreams(this._peer) {
    _peer.notificationHandlers[RemoteProtocol.streamCancel] = (params) {
      if (params case {'stream': final int id}) unawaited(cancel(id));
    };
  }

  /// Unacked channel threshold past which coalescable watch streams hold
  /// events locally instead of queuing them into [ResumableChannel].
  static const highWatermark = 16 << 20;
  static const lowWatermark = 8 << 20;

  final RpcPeer _peer;
  final Map<int, StreamSubscription<Object?>> _open = {};
  final Map<int, StreamCoalescer> _coalescers = {};
  ResumableChannel? _channel;
  int _nextId = 0;

  /// Binds [channel] so coalescable watch streams defer events while unlinked
  /// or under backpressure, flushing once the link drains.
  void attachChannel(ResumableChannel channel) {
    _channel?.removeDrainListener(_flushCoalesced);
    _channel = channel;
    channel.addDrainListener(_flushCoalesced);
  }

  bool get _shouldCoalesce {
    final channel = _channel;
    if (channel == null) return false;
    return !channel.linked || channel.unackedLength >= highWatermark;
  }

  void _flushCoalesced() {
    final channel = _channel;
    if (channel == null ||
        !channel.linked ||
        channel.unackedLength > lowWatermark) {
      return;
    }
    for (final MapEntry(key: id, value: coalescer) in [
      ..._coalescers.entries,
    ]) {
      if (!_open.containsKey(id)) continue;
      for (final item in coalescer.take()) {
        _peer.notify(RemoteProtocol.streamData, {'stream': id, 'data': item});
      }
    }
  }

  /// Sends [source]'s items, as JSON; its id, for the app to tell them by.
  /// When [coalesce] is provided, items arriving while the channel is unlinked
  /// or congested are coalesced until the link drains.
  int open(Stream<Object?> source, {StreamCoalescer? coalesce}) {
    final id = ++_nextId;
    if (coalesce != null) _coalescers[id] = coalesce;
    _open[id] = source.listen(
      (item) {
        if (coalesce != null && _shouldCoalesce) {
          coalesce.add(item);
          return;
        }
        _peer.notify(RemoteProtocol.streamData, {'stream': id, 'data': item});
      },
      onError: (Object error, StackTrace stack) {
        _coalescers.remove(id);
        _peer.notify(RemoteProtocol.streamError, {
          'stream': id,
          'error': RpcError.from(error, stack).toJson(),
        });
        unawaited(cancel(id));
      },
      onDone: () {
        _open.remove(id);
        final pending = _coalescers.remove(id);
        if (pending != null) {
          for (final item in pending.take()) {
            _peer.notify(RemoteProtocol.streamData, {
              'stream': id,
              'data': item,
            });
          }
        }
        _peer.notify(RemoteProtocol.streamDone, {'stream': id});
      },
      cancelOnError: true,
    );
    return id;
  }

  Future<void> cancel(int id) async {
    _coalescers.remove(id);
    await _open.remove(id)?.cancel();
  }

  Future<void> closeAll() async {
    _channel?.removeDrainListener(_flushCoalesced);
    _channel = null;
    _coalescers.clear();
    final open = [..._open.values];
    _open.clear();
    await Future.wait([for (final subscription in open) subscription.cancel()]);
  }
}
