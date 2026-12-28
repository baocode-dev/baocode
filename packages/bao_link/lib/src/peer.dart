import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'connection.dart';
import 'protocol.dart';
import 'session_mirror.dart';

/// A request the other end turned down, or could not carry out.
class LinkRemoteException implements Exception {
  const LinkRemoteException(this.code, this.message);

  /// What went wrong, for code: `unknown`, `notFound`, `failed`, …
  final String code;
  final String message;

  @override
  String toString() => 'LinkRemoteException($code): $message';
}

/// Something one end tells the other, unasked.
class LinkEvent {
  const LinkEvent(this.name, this.data);

  final String name;
  final Object? data;
}

/// Answers a request: what it returns (as JSON) is the result; a
/// [LinkRemoteException] thrown, the error. A request on a stream of its
/// own ([LinkMethods.bulk]) may be answered with [LinkPieces], and may
/// have come with them ([LinkPeer.piecesOf]).
typedef LinkRequestHandler = FutureOr<Object?> Function(
  String method,
  Map<String, Object?> params,
);

/// Answers a long-lived duplex binary channel request ([LinkPeer.openChannel]):
/// what it returns is sent back as the JSON handshake reply, after which
/// [channel] stays open both ways until either end closes it. Throwing a
/// [LinkRemoteException] rejects the channel cleanly.
typedef LinkChannelHandler = FutureOr<Map<String, Object?>> Function(
  String method,
  Map<String, Object?> params,
  LinkChannel channel,
);

/// A long-lived duplex binary channel on its own [LinkStream], established by
/// an initial JSON handshake ([LinkPeer.openChannel] / [LinkChannelHandler]).
class LinkChannel {
  LinkChannel._(this._stream, this._messages, this.handshake, [this._ready]) {
    _controller = StreamController<Uint8List>(
      onListen: _pump,
      onResume: _pump,
      onCancel: () {
        unawaited(close());
      },
    );
  }

  final LinkStream _stream;
  final StreamIterator<Uint8List> _messages;
  final Future<void>? _ready;

  /// The handshake payload from the other end: for the opener
  /// ([LinkPeer.openChannel]), the handler's reply map; for the handler
  /// ([LinkChannelHandler]), the opener's request params.
  final Map<String, Object?> handshake;

  late final StreamController<Uint8List> _controller;
  final _closedCompleter = Completer<void>();
  bool _closed = false;
  bool _pumping = false;

  /// Binary messages arriving after the initial JSON handshake, until either
  /// end closes the channel or the stream breaks. Listened to once.
  Stream<Uint8List> get incoming => _controller.stream;

  /// Completes once the channel has closed.
  Future<void> get done => _closedCompleter.future;

  /// Whether this channel has been closed.
  bool get isClosed => _closed;

  /// Sends [message] without transport compression (e.g. H.264 video frames).
  Future<void> sendRaw(Uint8List message) async {
    if (_ready case final ready?) await ready;
    if (_closed) throw const LinkClosedException('closed');
    try {
      await _stream.sendRaw(message);
    } on LinkClosedException {
      unawaited(close());
      rethrow;
    }
  }

  /// Sends [message] with standard stream framing.
  Future<void> send(Uint8List message) async {
    if (_ready case final ready?) await ready;
    if (_closed) throw const LinkClosedException('closed');
    try {
      await _stream.send(message);
    } on LinkClosedException {
      unawaited(close());
      rethrow;
    }
  }

  /// Closes the channel immediately both ways, dropping any queued writes and
  /// ending any active read.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _stream.reset();
    unawaited(_messages.cancel());
    if (!_controller.isClosed) unawaited(_controller.close());
    if (!_closedCompleter.isCompleted) _closedCompleter.complete();
  }

  /// Marks this channel closed without touching the underlying stream (used
  /// when rejecting a channel handshake before replying and finishing cleanly).
  void _abort() {
    if (_closed) return;
    _closed = true;
    if (!_controller.isClosed) unawaited(_controller.close());
    if (!_closedCompleter.isCompleted) _closedCompleter.complete();
  }

  Future<void> _pump() async {
    if (_pumping || _closed) return;
    _pumping = true;
    try {
      while (!_closed && !_controller.isPaused && !_controller.isClosed) {
        final bool hasNext;
        try {
          hasNext = await _messages.moveNext();
        } on Object catch (error, stack) {
          if (!_closed && !_controller.isClosed) {
            _controller.addError(error, stack);
          }
          unawaited(close());
          return;
        }
        if (!hasNext) {
          unawaited(close());
          return;
        }
        if (_closed || _controller.isClosed) return;
        _controller.add(_messages.current);
      }
    } finally {
      _pumping = false;
    }
  }
}

/// Canonical payload for answering [LinkMethods.ping].
Map<String, Object?> linkPingReply({int? ts}) => {
  'ok': true,
  'ts': ts ?? DateTime.now().millisecondsSinceEpoch,
};

/// Returns `true` when [bytes] looks like already-compressed or binary data
/// (magic headers for common media/archive formats, or a NUL byte in the first
/// 512 bytes) so piece transfers can skip wasted deflate work via `sendRaw`.
bool shouldSendRawPiece(Uint8List bytes) {
  if (bytes.isEmpty) return false;
  final n = bytes.length;
  // JPEG
  if (n >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
    return true;
  }
  // PNG
  if (n >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return true;
  }
  // GIF
  if (n >= 4 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38) {
    return true;
  }
  // RIFF / WebP / WAV / AVI
  if (n >= 4 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46) {
    return true;
  }
  // ZIP / DOCX / APK / JAR
  if (n >= 4 &&
      bytes[0] == 0x50 &&
      bytes[1] == 0x4B &&
      (bytes[2] == 0x03 || bytes[2] == 0x05 || bytes[2] == 0x07) &&
      (bytes[3] == 0x04 || bytes[3] == 0x06 || bytes[3] == 0x08)) {
    return true;
  }
  // GZIP
  if (n >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B) return true;
  // ZSTD
  if (n >= 4 &&
      bytes[0] == 0x28 &&
      bytes[1] == 0xB5 &&
      bytes[2] == 0x2F &&
      bytes[3] == 0xFD) {
    return true;
  }
  // PDF
  if (n >= 4 &&
      bytes[0] == 0x25 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x44 &&
      bytes[3] == 0x46) {
    return true;
  }
  // MP4 / MOV / HEIC (`ftyp`)
  if (n >= 8 &&
      bytes[4] == 0x66 &&
      bytes[5] == 0x74 &&
      bytes[6] == 0x79 &&
      bytes[7] == 0x70) {
    return true;
  }
  // 7z / XZ / BZip2 / RAR / WebM
  if (n >= 4 &&
      bytes[0] == 0x37 &&
      bytes[1] == 0x7A &&
      bytes[2] == 0xBC &&
      bytes[3] == 0xAF) {
    return true;
  }
  if (n >= 6 &&
      bytes[0] == 0xFD &&
      bytes[1] == 0x37 &&
      bytes[2] == 0x7A &&
      bytes[3] == 0x58 &&
      bytes[4] == 0x5A &&
      bytes[5] == 0x00) {
    return true;
  }
  if (n >= 3 && bytes[0] == 0x42 && bytes[1] == 0x5A && bytes[2] == 0x68) {
    return true;
  }
  if (n >= 4 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x61 &&
      bytes[2] == 0x72 &&
      bytes[3] == 0x21) {
    return true;
  }
  if (n >= 4 &&
      bytes[0] == 0x1A &&
      bytes[1] == 0x45 &&
      bytes[2] == 0xDF &&
      bytes[3] == 0xA3) {
    return true;
  }
  // NUL byte in prefix (never appears in UTF-8 text, including CJK/emoji).
  final probe = n < 512 ? n : 512;
  for (var i = 0; i < probe; i++) {
    if (bytes[i] == 0) return true;
  }
  return false;
}

/// A file's bytes, of any size, on a stream of their own: after the
/// request ([LinkPeer.callWithPieces]), or after the answer, `{"size",
/// "pieces": true}` ([LinkPeer.fetch]); one message a piece, of at most
/// [LinkLimits.piece], till the stream is finished.
class LinkPieces {
  const LinkPieces(
    this.size,
    this.bytes, {
    this.offset = 0,
    this.totalSize,
    this.raw,
  });

  /// All the bytes in this stream, as said beforehand.
  final int size;

  /// Starting byte offset within the full file when resuming (`0` for a full
  /// transfer).
  final int offset;

  /// Full file size in bytes when reported by the sender.
  final int? totalSize;

  /// Whether pieces bypass transport compression via [LinkStream.sendRaw].
  /// When `null` (default), the first piece is sniffed with [shouldSendRawPiece].
  final bool? raw;

  /// The bytes, in pieces as they come; an error if fewer than [size]
  /// came. Listened to once; cancelled, the stream is given up.
  final Stream<Uint8List> bytes;
}

/// Requests, answers and events, as JSON, over a [LinkConnection]: the same
/// on both ends.
///
/// The dialler opens the first stream, the control stream: requests,
/// answers and events in order.
///
/// - a request: `{"id": 1, "m": "send", "p": {…}}`;
/// - its answer: `{"id": 1, "r": …}`, or `{"id": 1, "e": {"c": …, "m": …}}`;
/// - an event: `{"ev": "session", "p": …}`.
///
/// A request for something large ([LinkMethods.bulk]: a file, a picture)
/// goes on a stream of its own instead, its answer back on it, so that it
/// holds up nothing on the control stream.
class LinkPeer {
  LinkPeer._(
    this.connection,
    this._control,
    this._onRequest,
    this._onChannel,
    this.mirror,
  ) {
    _control.messages.listen(
      _receive,
      onError: (Object _) => _end(),
      onDone: _end,
    );
    unawaited(connection.closed.then((_) => _end()));
  }

  /// The dialler's end: opens the control stream. With [mirror], session
  /// updates come out whole however slim they come in (the phone's).
  static Future<LinkPeer> connect(
    LinkConnection connection, {
    LinkRequestHandler? onRequest,
    LinkChannelHandler? onChannel,
    LinkSessionMirror? mirror,
  }) async {
    final control = await connection.open();
    final peer = LinkPeer._(connection, control, onRequest, onChannel, mirror);
    peer._takeStreams(connection.incoming);
    return peer;
  }

  /// The other end: the first stream the dialler opens is the control
  /// stream; it has [timeout] to open it.
  static Future<LinkPeer> accept(
    LinkConnection connection, {
    LinkRequestHandler? onRequest,
    LinkChannelHandler? onChannel,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final first = Completer<LinkStream>();
    final rest = StreamController<LinkStream>();
    late final StreamSubscription<LinkStream> subscription;
    subscription = connection.incoming.listen(
      (stream) => first.isCompleted ? rest.add(stream) : first.complete(stream),
      onError: (Object error) {
        if (!first.isCompleted) first.completeError(error);
      },
      onDone: () {
        if (!first.isCompleted) {
          first.completeError(const LinkClosedException('no control stream'));
        }
        unawaited(rest.close());
      },
    );
    final LinkStream control;
    try {
      control = await first.future.timeout(timeout);
    } on Object {
      await subscription.cancel();
      connection.close();
      rethrow;
    }
    final peer = LinkPeer._(connection, control, onRequest, onChannel, null);
    peer._takeStreams(rest.stream);
    return peer;
  }

  final LinkConnection connection;
  final LinkStream _control;
  LinkRequestHandler? _onRequest;
  LinkChannelHandler? _onChannel;

  /// What makes whole session updates of slim ones, on the phone.
  final LinkSessionMirror? mirror;

  set onRequest(LinkRequestHandler? handler) => _onRequest = handler;
  set onChannel(LinkChannelHandler? handler) => _onChannel = handler;

  int _nextId = 1;
  final Map<int, _Pending> _pending = {};
  final Set<LinkChannel> _channels = {};
  final _events = StreamController<LinkEvent>.broadcast();
  final _done = Completer<void>();

  /// The other end's events.
  Stream<LinkEvent> get events => _events.stream;

  /// Completes once the connection has ended.
  Future<void> get done => _done.future;

  bool get isClosed => _done.isCompleted;

  /// The other end's id, as the connection proved it.
  String get remote => connection.remote;

  /// Asks the other end [method]; its result.
  Future<Object?> call(
    String method, [
    Map<String, Object?> params = const {},
    Duration timeout = const Duration(seconds: 30),
  ]) {
    if (isClosed) return Future.error(const LinkClosedException('closed'));
    if (LinkMethods.bulk.contains(method)) {
      return _callOnStream(method, params, timeout);
    }
    if (method == LinkMethods.open && params['have'] == null) {
      // What is had of it from before: only what changed comes.
      if ((mirror, params['session']) case (final mirror?, final String id)) {
        if (mirror.have(id) case final have?) {
          params = {...params, 'have': have};
        }
      }
    }
    final id = _nextId++;
    final pending = _pending[id] = _Pending(method, params);
    if (method == LinkMethods.close && params['session'] is String) {
      mirror?.closed(params['session']! as String);
    }
    _write(_control, {'id': id, 'm': method, 'p': params});
    return pending.completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(id);
        throw TimeoutException('$method took too long', timeout);
      },
    );
  }

  /// Lightweight liveness probe over the control stream; returns measured RTT.
  /// Expects the peer to respond with `{"ok": true, "ts": ...}` (see
  /// [linkPingReply]).
  Future<Duration> ping({Duration timeout = const Duration(seconds: 3)}) async {
    final watch = Stopwatch()..start();
    final reply = await call(LinkMethods.ping, const {}, timeout);
    watch.stop();
    if (reply is Map && reply['ok'] == true) {
      return watch.elapsed;
    }
    throw const LinkRemoteException('failed', 'Bad ping answer');
  }

  Future<Object?> _callOnStream(
    String method,
    Map<String, Object?> params,
    Duration timeout,
  ) async {
    final stream = await connection.open();
    try {
      return await () async {
        _write(stream, {'id': 0, 'm': method, 'p': params});
        unawaited(stream.finish().catchError((Object _) {}));
        final message = await stream.messages.first;
        return switch (_decode(message)) {
          {'e': {'c': final String code, 'm': final String text}} =>
            throw LinkRemoteException(code, text),
          final Map<String, Object?> answer => answer['r'],
          _ => throw const LinkRemoteException('failed', 'Bad answer'),
        };
      }().timeout(timeout);
    } on StateError {
      // Ended with no answer.
      throw const LinkClosedException('no answer');
    } on TimeoutException {
      stream.reset();
      throw TimeoutException('$method took too long', timeout);
    }
  }

  /// Asks the other end [method] on a stream of its own, an answer of any
  /// size: [LinkPieces] when it comes in them (waiting [idle] at most for
  /// each), else the result as [call]'s.
  Future<Object?> fetch(
    String method, [
    Map<String, Object?> params = const {},
    Duration timeout = const Duration(seconds: 30),
    Duration idle = const Duration(seconds: 30),
  ]) async {
    if (isClosed) throw const LinkClosedException('closed');
    final stream = await connection.open();
    final messages = StreamIterator(stream.messages);
    try {
      _write(stream, {'id': 0, 'm': method, 'p': params});
      unawaited(stream.finish().catchError((Object _) {}));
      if (!await messages.moveNext().timeout(timeout)) {
        throw const LinkClosedException('no answer');
      }
      final result = _result(messages.current);
      if (result case {'pieces': true, 'size': final int size}) {
        final offset = switch (result['offset']) {
          final int value when value > 0 => value,
          _ => 0,
        };
        final totalSize = switch (result['totalSize']) {
          final int value when value >= 0 => value,
          _ => null,
        };
        return LinkPieces(
          size,
          _pieces(stream, messages, size, idle),
          offset: offset,
          totalSize: totalSize,
        );
      }
      unawaited(messages.cancel());
      return result;
    } on TimeoutException {
      stream.reset();
      throw TimeoutException('$method took too long', timeout);
    } on Object {
      stream.reset();
      rethrow;
    }
  }

  /// Asks the other end [method] on a stream of its own, [pieces] (a
  /// file's bytes, [size] of them, in any pieces) sent after the request,
  /// waiting [idle] at most for the other end to take each; its result.
  /// The other end gets them as [piecesOf] its params.
  ///
  /// When [raw] is `true`, pieces are sent via [LinkStream.sendRaw] to skip
  /// deflate. When `null` (default), the first piece is sniffed with
  /// [shouldSendRawPiece].
  Future<Object?> callWithPieces(
    String method,
    Map<String, Object?> params,
    int size,
    Stream<Uint8List> pieces, {
    Duration timeout = const Duration(seconds: 30),
    Duration idle = const Duration(seconds: 30),
    bool? raw,
  }) async {
    if (isClosed) throw const LinkClosedException('closed');
    final stream = await connection.open();
    final messages = StreamIterator(stream.messages);
    // An answer before all is sent (turned down, a desktop before pieces,
    // which reads none of them, its flow control holding a send back): no
    // more of them.
    final answered = messages.moveNext();
    var done = false;
    final settled = answered
        .then((_) {}, onError: (Object _) {})
        .whenComplete(() => done = true);
    try {
      _write(stream, {
        'id': 0,
        'm': method,
        'p': {...params, 'size': size},
        'pieces': true,
      });
      var sent = 0;
      var sendRawMode = raw;
      await for (final piece in pieces) {
        if (piece.isNotEmpty) {
          sendRawMode ??= shouldSendRawPiece(piece);
        }
        final useRaw = sendRawMode ?? false;
        for (final part in _parts(piece)) {
          if (done) break;
          final send = (useRaw ? stream.sendRaw(part) : stream.send(part))
            ..catchError((Object _) {});
          await Future.any([send, settled]).timeout(idle);
          if (done) break;
          sent += part.length;
        }
        if (done) break;
      }
      if (!done && sent != size) {
        throw StateError('$sent bytes of $size');
      }
      final early = done;
      if (!early) await stream.finish().timeout(idle);
      if (!await answered.timeout(timeout)) {
        throw const LinkClosedException('no answer');
      }
      // Not all sent: the rest, queued, dropped.
      if (early) stream.reset();
      return _result(messages.current);
    } on TimeoutException {
      stream.reset();
      throw TimeoutException('$method took too long', timeout);
    } on Object {
      stream.reset();
      rethrow;
    } finally {
      unawaited(messages.cancel());
    }
  }

  /// Opens a long-lived duplex binary channel for [method] on its own stream.
  /// Sends `{"id": 0, "m": method, "p": params, "channel": true}` and waits for
  /// the first JSON reply (`{"id": 0, "r": {...}}`, or throws
  /// [LinkRemoteException] on `e`). After the handshake succeeds, the stream
  /// stays open both ways until either end closes the returned [LinkChannel].
  Future<LinkChannel> openChannel(
    String method, [
    Map<String, Object?> params = const {},
    Duration timeout = const Duration(seconds: 30),
  ]) async {
    if (isClosed) throw const LinkClosedException('closed');
    final stream = await connection.open();
    final messages = StreamIterator(stream.messages);
    try {
      await stream
          .send(
            Uint8List.fromList(
              utf8.encode(
                jsonEncode({
                  'id': 0,
                  'm': method,
                  'p': params,
                  'channel': true,
                }),
              ),
            ),
          )
          .timeout(timeout);
      if (!await messages.moveNext().timeout(timeout)) {
        throw const LinkClosedException('no answer');
      }
      final result = _result(messages.current);
      final handshake = switch (result) {
        final Map<String, Object?> map => map,
        _ => const <String, Object?>{},
      };
      final channel = LinkChannel._(stream, messages, handshake);
      _trackChannel(channel);
      return channel;
    } on TimeoutException {
      stream.reset();
      unawaited(messages.cancel());
      throw TimeoutException('$method took too long', timeout);
    } on Object {
      stream.reset();
      unawaited(messages.cancel());
      rethrow;
    }
  }

  void _trackChannel(LinkChannel channel) {
    if (isClosed) {
      unawaited(channel.close());
      return;
    }
    _channels.add(channel);
    unawaited(channel.done.whenComplete(() => _channels.remove(channel)));
  }

  /// The pieces sent with the request [params] came in, if it came with
  /// any ([callWithPieces]).
  static LinkPieces? piecesOf(Map<String, Object?> params) =>
      switch (params[_piecesKey]) {
        final LinkPieces pieces => pieces,
        _ => null,
      };

  /// Where [piecesOf] finds them: no key of JSON's, which a request could
  /// only give a string or such, never [LinkPieces].
  static const _piecesKey = r'$pieces';

  /// [bytes] in parts of at most [LinkLimits.piece].
  static Iterable<Uint8List> _parts(Uint8List bytes) sync* {
    if (bytes.length <= LinkLimits.piece) {
      yield bytes;
      return;
    }
    for (var start = 0; start < bytes.length; start += LinkLimits.piece) {
      final end = start + LinkLimits.piece;
      yield Uint8List.sublistView(
        bytes,
        start,
        end < bytes.length ? end : bytes.length,
      );
    }
  }

  /// What is left of [messages], [stream]'s, as the pieces of [size]
  /// bytes; each waited on [idle] at most. Given up when no longer
  /// listened to.
  static Stream<Uint8List> _pieces(
    LinkStream stream,
    StreamIterator<Uint8List> messages,
    int size,
    Duration idle,
  ) async* {
    var got = 0;
    var ended = false;
    try {
      while (await messages.moveNext().timeout(idle)) {
        got += messages.current.length;
        if (got > size) throw StateError('More than $size bytes');
        yield messages.current;
      }
      ended = true;
      if (got != size) {
        throw LinkClosedException('$got bytes of $size');
      }
    } finally {
      if (!ended) {
        stream.reset();
        unawaited(messages.cancel());
      }
    }
  }

  /// An answer's result; its error thrown.
  static Object? _result(Uint8List message) => switch (_decode(message)) {
    {'e': {'c': final String code, 'm': final String text}} =>
      throw LinkRemoteException(code, text),
    final Map<String, Object?> answer => answer['r'],
    _ => throw const LinkRemoteException('failed', 'Bad answer'),
  };

  /// Tells the other end [name]; completes once handed to the stream
  /// (subject to its flow control).
  Future<void> emit(String name, [Object? data]) =>
      isClosed ? Future.value() : _write(_control, {'ev': name, 'p': data});

  Future<void> _write(LinkStream stream, Map<String, Object?> message) => stream
      .send(Uint8List.fromList(utf8.encode(jsonEncode(message))))
      .catchError((Object _) {});

  static Object? _decode(Uint8List bytes) {
    try {
      return jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return null;
    }
  }

  void _receive(Uint8List bytes) {
    final message = _decode(bytes);
    switch (message) {
      case {'ev': final String name}:
        _event(name, message['p']);
      case {'id': final int id, 'm': final String method}:
        unawaited(
          _answer(method, message['p']).then((answer) {
            if (isClosed) return;
            _write(_control, {
              'id': id,
              // Pieces go on a stream of their own, not this one.
              ...answer['r'] is LinkPieces
                  ? const {
                      'e': {'c': 'failed', 'm': 'Pieces on the control stream'},
                    }
                  : answer,
            });
          }),
        );
      case {
        'id': final int id,
        'e': {'c': final String code, 'm': final String text},
      }:
        _pending
            .remove(id)
            ?.completer
            .completeError(LinkRemoteException(code, text));
      case {'id': final int id}:
        final pending = _pending.remove(id);
        if (pending == null) return;
        // Kept in step here, in the order things came, whenever the
        // caller gets to the answer; and told the app in that order too,
        // among the updates (which it would otherwise get to first, or
        // after, as it happens).
        if (mirror case final mirror?) {
          if (_mirrorAnswer(mirror, pending, message['r']) case final event?) {
            _events.add(event);
          }
        }
        pending.completer.complete(message['r']);
    }
  }

  /// [result] of [pending] kept by [mirror]; the event that tells the app
  /// of it, if it is of a session.
  LinkEvent? _mirrorAnswer(
    LinkSessionMirror mirror,
    _Pending pending,
    Object? result,
  ) {
    switch ((pending.method, result)) {
      case (LinkMethods.open, final Map<String, Object?> update):
        return switch (mirror.opened(update)) {
          final whole? => LinkEvent(LinkEvents.session, whole),
          null => LinkEvent(LinkEvents.resync, {'session': update['session']}),
        };
      case (LinkMethods.earlier, {'items': final List<Object?> items}):
        if (pending.params['session'] case final String session) {
          mirror.earlier(session, items);
          return LinkEvent(LinkEvents.earlier, {
            'session': session,
            'items': items,
            'earlier': (result as Map)['earlier'],
          });
        }
    }
    return null;
  }

  void _event(String name, Object? data) {
    final mirror = this.mirror;
    if (name == LinkEvents.session &&
        data is Map<String, Object?> &&
        mirror != null) {
      if (data case {'session': final String session, 'seq': final int seq}) {
        unawaited(emit(LinkEvents.ack, {'session': session, 'seq': seq}));
      }
      if (mirror.stale(data)) return;
      final whole = mirror.apply(data);
      _events.add(
        whole == null
            ? LinkEvent(LinkEvents.resync, {'session': data['session']})
            : LinkEvent(name, whole),
      );
      return;
    }
    _events.add(LinkEvent(name, data));
  }

  /// Takes the request streams the other end opens.
  void _takeStreams(Stream<LinkStream> streams) {
    streams.listen(
      (stream) => unawaited(_serve(stream)),
      onError: (Object _) {},
    );
  }

  Future<void> _serve(LinkStream stream) async {
    final messages = StreamIterator(stream.messages);
    var handedOff = false;
    try {
      if (!await messages.moveNext().timeout(const Duration(seconds: 30))) {
        throw const LinkClosedException('no request');
      }
      final request = _decode(messages.current);
      if (request is Map<String, Object?> &&
          request['m'] is String &&
          request['channel'] == true) {
        final params = switch (request['p']) {
          final Map<String, Object?> params => params,
          _ => const <String, Object?>{},
        };
        handedOff = true;
        await _serveChannel(stream, messages, request['m']! as String, params);
        return;
      }
      final Map<String, Object?> answer;
      if (request is Map<String, Object?> && request['m'] is String) {
        var params = switch (request['p']) {
          final Map<String, Object?> params => params,
          _ => const <String, Object?>{},
        };
        if (request['pieces'] == true) {
          final size = params['size'];
          if (size is! int || size < 0) {
            throw const LinkRemoteException('bad', 'No size');
          }
          params = {
            ...params,
            _piecesKey: LinkPieces(
              size,
              _pieces(stream, messages, size, const Duration(seconds: 30)),
            ),
          };
        }
        answer = await _answer(request['m']! as String, params);
      } else {
        answer = const {
          'e': {'c': 'failed', 'm': 'Bad request'},
        };
      }
      if (isClosed) return;
      if (answer['r'] case final LinkPieces pieces) {
        _write(stream, {
          'id': 0,
          'r': {
            'size': pieces.size,
            'pieces': true,
            if (pieces.offset > 0) 'offset': pieces.offset,
            'totalSize': ?pieces.totalSize,
          },
        });
        var sent = 0;
        var sendRawMode = pieces.raw;
        await for (final piece in pieces.bytes) {
          if (piece.isNotEmpty) {
            sendRawMode ??= shouldSendRawPiece(piece);
          }
          final useRaw = sendRawMode ?? false;
          for (final part in _parts(piece)) {
            if (useRaw) {
              await stream.sendRaw(part);
            } else {
              await stream.send(part);
            }
            sent += part.length;
          }
        }
        // Fewer than said: given up, for the other end to see it cut short.
        if (sent != pieces.size) throw StateError('$sent of ${pieces.size}');
      } else {
        _write(stream, {'id': 0, ...answer});
      }
      await stream.finish();
    } on Object {
      if (!handedOff) stream.reset();
    } finally {
      if (!handedOff) unawaited(messages.cancel());
    }
  }

  Future<void> _serveChannel(
    LinkStream stream,
    StreamIterator<Uint8List> messages,
    String method,
    Map<String, Object?> params,
  ) async {
    final handler = _onChannel;
    if (handler == null) {
      try {
        if (!isClosed) {
          await _write(stream, {
            'id': 0,
            'e': {'c': LinkErrors.unknown, 'm': 'No such channel: $method'},
          });
          await stream.finish();
        }
      } on Object {
        stream.reset();
      } finally {
        unawaited(messages.cancel());
      }
      return;
    }

    final ready = Completer<void>();
    final channel = LinkChannel._(stream, messages, params, ready.future);
    final Map<String, Object?> reply;
    try {
      reply = await handler(method, params, channel);
    } on LinkRemoteException catch (error) {
      channel._abort();
      ready.complete();
      try {
        if (!isClosed) {
          await _write(stream, {
            'id': 0,
            'e': {'c': error.code, 'm': error.message},
          });
          await stream.finish();
        }
      } on Object {
        stream.reset();
      } finally {
        unawaited(messages.cancel());
      }
      return;
    } on Object catch (error) {
      channel._abort();
      ready.complete();
      try {
        if (!isClosed) {
          await _write(stream, {
            'id': 0,
            'e': {'c': 'failed', 'm': '$error'},
          });
          await stream.finish();
        }
      } on Object {
        stream.reset();
      } finally {
        unawaited(messages.cancel());
      }
      return;
    }

    if (isClosed || channel.isClosed) {
      unawaited(channel.close());
      ready.complete();
      return;
    }

    try {
      await stream.send(
        Uint8List.fromList(utf8.encode(jsonEncode({'id': 0, 'r': reply}))),
      );
    } on Object {
      unawaited(channel.close());
      ready.complete();
      return;
    }
    _trackChannel(channel);
    ready.complete();
  }

  Future<Map<String, Object?>> _answer(String method, Object? params) async {
    final handler = _onRequest;
    try {
      if (handler == null) {
        throw LinkRemoteException('unknown', 'No such request: $method');
      }
      final result = await handler(
        method,
        params is Map<String, Object?> ? params : const {},
      );
      return {'r': result};
    } on LinkRemoteException catch (error) {
      return {
        'e': {'c': error.code, 'm': error.message},
      };
    } catch (error) {
      return {
        'e': {'c': 'failed', 'm': '$error'},
      };
    }
  }

  void _end() {
    if (_done.isCompleted) return;
    for (final pending in _pending.values) {
      pending.completer.completeError(const LinkClosedException('closed'));
    }
    _pending.clear();
    for (final channel in _channels.toList()) {
      unawaited(channel.close());
    }
    _channels.clear();
    if (!_events.isClosed) unawaited(_events.close());
    _done.complete();
    connection.close();
  }

  Future<void> close() async => _end();
}

class _Pending {
  _Pending(this.method, this.params);

  final String method;
  final Map<String, Object?> params;
  final completer = Completer<Object?>();
}
