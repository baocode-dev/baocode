import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:bao_link/blob.dart';
import 'package:bao_link/mesh.dart';
import 'package:bao_link/v3.dart';
// `bao_proto` is a workspace package transitively referenced through `bao_link`.
// ignore: depend_on_referenced_packages
import 'package:bao_proto/bao_proto.dart' as pb;
import 'package:bao_remote/client.dart'
    show MuxProtocol, RemoteProtocol, RemoteTarget, TcpMuxClient;
import 'package:bao_remote/server.dart' show ServerSession;
import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

/// Extension marker written in place of a canonical `RawTunnelOpen` protobuf
/// length when opening auxiliary raw sub-streams (`rpc`, `blob`, `ssh_jump`)
/// over `STREAM_KIND_RAW_TUNNEL`.
///
/// Canonical `RawTunnelOpen` headers use `[u32_be len][proto bytes]` where
/// `1 <= len <= maxRawTunnelHeaderBytes`, so `0xFFFFFFFF` never collides.
const int rawTunnelExtMarker = 0xFFFFFFFF;

/// Maximum serialized length accepted for a `RawTunnelOpen`, `RawTunnelAck`,
/// or extension JSON header frame.
const int maxRawTunnelHeaderBytes = 64 * 1024;

/// Extension sub-stream discriminators following [rawTunnelExtMarker].
abstract final class RawTunnelExtKind {
  static const int rpc = 0x01;
  static const int blob = 0x05;
  static const int sshJump = 0x06;
}

/// RPC method names handled by [RemoteHostBroker] over `V3Peer`.
abstract final class RemoteBrokerMethods {
  static const String openSession = 'remote.openSession';
  static const String closeSession = 'remote.closeSession';
  static const String sshJump = 'remote.sshJump';
}

/// Strict allowlist of server target platforms accepted in cache paths.
const Set<String> allowedServerPlatforms = {
  'linux-x64',
  'linux-arm64',
  'linux-riscv64',
  'darwin-x64',
  'darwin-arm64',
  'windows-x64',
  'windows-arm64',
};

final RegExp _safeServerVersionPattern = RegExp(
  r'^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$',
);

final RegExp _safeSessionIdPattern = RegExp(
  r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$',
);

/// Validates a `baocode-server` version string before path construction.
bool isSafeBrokerServerVersion(String version) =>
    _safeServerVersionPattern.hasMatch(version) &&
    !version.contains('..') &&
    !version.contains('/') &&
    !version.contains(r'\');

/// Validates a remote session identifier before path construction.
bool isSafeBrokerSessionId(String sessionId) =>
    _safeSessionIdPattern.hasMatch(sessionId) &&
    !sessionId.contains('..') &&
    !sessionId.contains('/') &&
    !sessionId.contains(r'\');

/// Returns the canonical platform identifier for this host machine.
String currentHostServerPlatform() {
  final os = Platform.isMacOS
      ? 'darwin'
      : Platform.isWindows
      ? 'windows'
      : 'linux';
  final rawArch = Platform.version.toLowerCase();
  final arch = rawArch.contains('arm64') || rawArch.contains('aarch64')
      ? 'arm64'
      : rawArch.contains('riscv64')
      ? 'riscv64'
      : 'x64';
  return '$os-$arch';
}

/// Hex-encodes raw bytes as lowercase hexadecimal.
String bytesToHexLower(List<int> bytes) {
  final out = StringBuffer();
  for (final b in bytes) {
    out.write((b & 0xFF).toRadixString(16).padLeft(2, '0'));
  }
  return out.toString();
}

/// Decodes a 64-char hex SHA-256 string to 32 raw bytes.
Uint8List hexToBytes(String hex) {
  final normalized = hex.trim().toLowerCase();
  if (normalized.length.isOdd) {
    throw FormatException('Hex string must have even length: $hex');
  }
  final out = Uint8List(normalized.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(normalized.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

/// Computes the lowercase hex SHA-256 digest of [file] using streaming reads.
Future<String> computeFileSha256Hex(File file) async {
  final digest = await crypto.sha256.bind(file.openRead()).first;
  return '$digest';
}

/// Encodes a length-prefixed header frame: `[u32_be len][payload]`.
Uint8List encodeLengthPrefixedFrame(List<int> payload) {
  if (payload.isEmpty || payload.length > maxRawTunnelHeaderBytes) {
    throw ArgumentError.value(
      payload.length,
      'payload.length',
      'must be within 1..$maxRawTunnelHeaderBytes',
    );
  }
  final out = Uint8List(4 + payload.length);
  ByteData.sublistView(out).setUint32(0, payload.length, Endian.big);
  out.setRange(4, out.length, payload);
  return out;
}

/// Encodes an extension header frame:
/// `[u32_be 0xFFFFFFFF][u8 extKind][u32_be len][utf8 json]`.
Uint8List encodeRawTunnelExtHeader(int extKind, Map<String, Object?> meta) {
  final jsonBytes = utf8.encode(jsonEncode(meta));
  if (jsonBytes.length > maxRawTunnelHeaderBytes) {
    throw ArgumentError.value(
      jsonBytes.length,
      'meta',
      'exceeds $maxRawTunnelHeaderBytes bytes',
    );
  }
  final out = Uint8List(9 + jsonBytes.length);
  final view = ByteData.sublistView(out);
  view.setUint32(0, rawTunnelExtMarker, Endian.big);
  view.setUint8(4, extKind & 0xFF);
  view.setUint32(5, jsonBytes.length, Endian.big);
  out.setRange(9, out.length, jsonBytes);
  return out;
}

/// Buffered reader over a [V3RawStream] that parses bounded opening headers
/// without losing any subsequent raw bytes delivered in the same chunk.
final class V3RawStreamReader {
  V3RawStreamReader(this._stream) {
    _sub = _stream.bytes.listen(
      _onData,
      onError: _onError,
      onDone: _onDone,
      cancelOnError: false,
    );
  }

  final V3RawStream _stream;
  late final StreamSubscription<Uint8List> _sub;
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  final StreamController<Uint8List> _rest = StreamController<Uint8List>();
  Completer<void>? _waiter;
  bool _handedOff = false;
  bool _done = false;
  Object? _error;

  Stream<Uint8List> get rest => _rest.stream;

  void _wake() {
    final waiter = _waiter;
    if (waiter != null && !waiter.isCompleted) {
      _waiter = null;
      waiter.complete();
    }
  }

  void _onData(Uint8List chunk) {
    if (_handedOff) {
      if (!_rest.isClosed && chunk.isNotEmpty) _rest.add(chunk);
      return;
    }
    if (chunk.isNotEmpty) {
      _buffer.add(chunk);
      _wake();
    }
  }

  void _onError(Object error) {
    _error ??= error;
    if (_handedOff) {
      if (!_rest.isClosed) _rest.addError(error);
      return;
    }
    _wake();
  }

  void _onDone() {
    _done = true;
    if (_handedOff) {
      if (!_rest.isClosed) unawaited(_rest.close());
      return;
    }
    _wake();
  }

  Future<void> _waitMore() {
    if (_done || _error != null) return Future<void>.value();
    final waiter = _waiter ??= Completer<void>();
    return waiter.future;
  }

  /// Reads exactly [count] bytes or throws [FormatException] on early EOF.
  Future<Uint8List> readExact(int count) async {
    assert(!_handedOff);
    if (count == 0) return Uint8List(0);
    while (_buffer.length < count) {
      if (_error case final error?) throw error;
      if (_done) {
        throw const FormatException('Stream closed before header completed');
      }
      await _waitMore();
    }
    final all = _buffer.takeBytes();
    final head = Uint8List.fromList(Uint8List.sublistView(all, 0, count));
    if (all.length > count) {
      _buffer.add(Uint8List.sublistView(all, count));
    }
    return head;
  }

  /// Reads a bounded `[u32_be len][bytes]` frame (used for `RawTunnelAck`).
  Future<Uint8List> readLengthPrefixedFrame({
    int maxBytes = maxRawTunnelHeaderBytes,
  }) async {
    final lenBytes = await readExact(4);
    final length = ByteData.sublistView(lenBytes).getUint32(0, Endian.big);
    if (length == 0 || length > maxBytes) {
      throw FormatException('Invalid raw tunnel frame length: $length');
    }
    return readExact(length);
  }

  /// Hands off all buffered and future raw bytes to [rest].
  void handoff() {
    if (_handedOff) return;
    _handedOff = true;
    if (_buffer.isNotEmpty) {
      _rest.add(_buffer.takeBytes());
    }
    if (_error case final error?) {
      if (!_rest.isClosed) _rest.addError(error);
    }
    if (_done && !_rest.isClosed) {
      unawaited(_rest.close());
    }
  }

  Future<void> cancel() async {
    await _sub.cancel();
    if (!_rest.isClosed) unawaited(_rest.close());
  }
}

/// Adapts a [V3RawStream] to [BlobByteChannel] for `BlobTransferSession`.
///
/// On the server side ([prependStreamKind] = `true`), injects the already-
/// consumed `0x04` `STREAM_KIND_BLOB` prefix byte on the first read so
/// `BlobTransferSession.serve` works verbatim over `V3Router`.
/// On the client side ([stripOutgoingStreamKind] = `true`), consumes the
/// leading `0x04` byte written by `BlobTransferSession.put`/`get`/`stat`
/// because `V3Connection.openRaw(StreamKind.STREAM_KIND_BLOB)` already sends
/// the prefix byte on the wire.
final class V3RawBlobByteChannel implements BlobByteChannel {
  V3RawBlobByteChannel(
    this._stream, {
    bool prependStreamKind = false,
    bool stripOutgoingStreamKind = false,
  }) : _pendingPrefix = prependStreamKind
           ? BlobTransferCodec.streamKindBlob
           : null,
       _stripOutgoingPrefix = stripOutgoingStreamKind {
    _sub = _stream.bytes.listen(
      (chunk) {
        if (chunk.isEmpty) return;
        _queue.add(chunk);
        _wake();
      },
      onError: (Object error) {
        _error ??= error;
        _wake();
      },
      onDone: () {
        _done = true;
        _wake();
      },
      cancelOnError: false,
    );
  }

  final V3RawStream _stream;
  late final StreamSubscription<Uint8List> _sub;
  final List<Uint8List> _queue = [];
  int? _pendingPrefix;
  bool _stripOutgoingPrefix;
  Completer<void>? _waiter;
  Object? _error;
  bool _done = false;

  void _wake() {
    final waiter = _waiter;
    if (waiter != null && !waiter.isCompleted) {
      _waiter = null;
      waiter.complete();
    }
  }

  @override
  Future<void> write(List<int> data) async {
    if (data.isEmpty) return;
    if (_stripOutgoingPrefix) {
      _stripOutgoingPrefix = false;
      if (data.first == BlobTransferCodec.streamKindBlob) {
        if (data.length == 1) return;
        await _stream.write(Uint8List.fromList(data.sublist(1)));
        return;
      }
    }
    await _stream.write(data is Uint8List ? data : Uint8List.fromList(data));
  }

  @override
  Future<Uint8List?> read({int maxBytes = 65536}) async {
    final prefix = _pendingPrefix;
    if (prefix != null) {
      _pendingPrefix = null;
      return Uint8List.fromList([prefix]);
    }
    while (_queue.isEmpty) {
      if (_error case final error?) throw error;
      if (_done) return null;
      final waiter = _waiter ??= Completer<void>();
      await waiter.future;
    }
    final first = _queue.first;
    if (first.length <= maxBytes) {
      _queue.removeAt(0);
      return first;
    }
    final head = Uint8List.fromList(Uint8List.sublistView(first, 0, maxBytes));
    _queue[0] = Uint8List.fromList(Uint8List.sublistView(first, maxBytes));
    return head;
  }

  @override
  Future<void> finish() => _stream.finish();

  @override
  void reset() {
    unawaited(_sub.cancel());
    _stream.reset();
  }
}

/// Activity state reported by [RemoteActiveSessionTracker] (#520).
enum RemoteActivityKind { spectating, writing, runningAgent }

/// One active remote peer session entry surfaced to host B's UI (#520).
final class RemoteActiveSessionEntry {
  const RemoteActiveSessionEntry({
    required this.sessionId,
    required this.peerId,
    required this.peerName,
    required this.projectRoot,
    required this.kind,
    required this.startedAt,
    required this.updatedAt,
  });

  final String sessionId;
  final String peerId;
  final String peerName;
  final String projectRoot;
  final RemoteActivityKind kind;
  final DateTime startedAt;
  final DateTime updatedAt;

  RemoteActiveSessionEntry copyWith({
    String? peerName,
    String? projectRoot,
    RemoteActivityKind? kind,
    DateTime? updatedAt,
  }) => RemoteActiveSessionEntry(
    sessionId: sessionId,
    peerId: peerId,
    peerName: peerName ?? this.peerName,
    projectRoot: projectRoot ?? this.projectRoot,
    kind: kind ?? this.kind,
    startedAt: startedAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );
}

/// Tracks which remote peers are currently active on host B's projects and
/// sessions (#520) so host B can show an activity banner and warn against
/// concurrent local/remote writes.
final class RemoteActiveSessionTracker {
  RemoteActiveSessionTracker({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Map<(String, String), RemoteActiveSessionEntry> _entries = {};
  final StreamController<List<RemoteActiveSessionEntry>> _changes =
      StreamController<List<RemoteActiveSessionEntry>>.broadcast();
  bool _disposed = false;

  /// Broadcast stream emitting a fresh snapshot after every change.
  Stream<List<RemoteActiveSessionEntry>> get changes => _changes.stream;

  /// Current immutable snapshot of all active remote peer entries.
  List<RemoteActiveSessionEntry> get snapshot =>
      List<RemoteActiveSessionEntry>.unmodifiable(_entries.values);

  /// Records or updates activity for `(peerId, sessionId)`.
  void markActive({
    required String peerId,
    required String sessionId,
    String? peerName,
    String projectRoot = '',
    RemoteActivityKind kind = RemoteActivityKind.spectating,
  }) {
    if (_disposed) return;
    final key = (peerId.toLowerCase(), sessionId);
    final now = _clock();
    final existing = _entries[key];
    _entries[key] = existing == null
        ? RemoteActiveSessionEntry(
            sessionId: sessionId,
            peerId: peerId.toLowerCase(),
            peerName: peerName ?? peerId,
            projectRoot: projectRoot,
            kind: kind,
            startedAt: now,
            updatedAt: now,
          )
        : existing.copyWith(
            peerName: peerName,
            projectRoot: projectRoot.isNotEmpty ? projectRoot : null,
            kind: kind,
            updatedAt: now,
          );
    _emit();
  }

  /// Removes a single session entry for [peerId] (or all sessions if
  /// [sessionId] is omitted).
  void markInactive(String peerId, {String? sessionId}) {
    if (_disposed) return;
    final normalized = peerId.toLowerCase();
    var removed = false;
    if (sessionId != null) {
      removed = _entries.remove((normalized, sessionId)) != null;
    } else {
      final keys = _entries.keys
          .where((k) => k.$1 == normalized)
          .toList(growable: false);
      for (final key in keys) {
        if (_entries.remove(key) != null) removed = true;
      }
    }
    if (removed) _emit();
  }

  /// Removes all entries associated with [peerId].
  void removePeer(String peerId) => markInactive(peerId);

  /// Active entries targeting [sessionId].
  List<RemoteActiveSessionEntry> entriesForSession(String sessionId) =>
      List<RemoteActiveSessionEntry>.unmodifiable(
        _entries.values.where((e) => e.sessionId == sessionId),
      );

  /// Active entries targeting [projectRoot].
  List<RemoteActiveSessionEntry> entriesForProject(String projectRoot) =>
      List<RemoteActiveSessionEntry>.unmodifiable(
        _entries.values.where((e) => e.projectRoot == projectRoot),
      );

  /// Whether another remote peer is actively writing or running an agent in
  /// [sessionId].
  bool hasActiveWriter(String sessionId, {String? excludingPeerId}) {
    final excluded = excludingPeerId?.toLowerCase();
    return _entries.values.any(
      (e) =>
          e.sessionId == sessionId &&
          (excluded == null || e.peerId != excluded) &&
          (e.kind == RemoteActivityKind.writing ||
              e.kind == RemoteActivityKind.runningAgent),
    );
  }

  void _emit() {
    if (!_changes.isClosed) {
      _changes.add(snapshot);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _entries.clear();
    unawaited(_changes.close());
  }
}

/// Interactive host approval request triggered when `AuthGuard` returns
/// [PermissionRequired] with `canPrompt == true`.
final class BrokerApprovalRequest {
  const BrokerApprovalRequest({
    required this.peerId,
    required this.scope,
    required this.detail,
    required this.reason,
  });

  final String peerId;
  final String scope;
  final Object? detail;
  final String reason;
}

/// Approval decision returned by the host UI or policy callback.
final class BrokerApprovalDecision {
  const BrokerApprovalDecision({
    required this.approved,
    this.duration = CapabilityGrantDuration.session,
    this.allowlist = const [],
    this.maxHops = 0,
  });

  static const denied = BrokerApprovalDecision(approved: false);

  final bool approved;
  final CapabilityGrantDuration duration;
  final List<String> allowlist;
  final int maxHops;
}

/// Host callback invoked to prompt the user when a peer requests a capability
/// that is missing or not allowlisted (`canPrompt == true`).
typedef BrokerApprovalHandler = Future<BrokerApprovalDecision> Function(
  BrokerApprovalRequest request,
);

/// Resolved server binary result from the 3-tier cache shortcut.
final class ServerCacheResolution {
  const ServerCacheResolution({
    required this.tier,
    this.binaryPath,
    this.sha256Hex,
    this.partialOffset = 0,
    this.existingVersions = const {},
  });

  final pb.ServerCacheTier tier;
  final String? binaryPath;
  final String? sha256Hex;
  final int partialOffset;
  final Map<String, String> existingVersions;
}

/// Implements the 3-tier `baocode-server` cache shortcut (#1130 + #1732):
/// 1. `SERVER_CACHE_TIER_CACHE_HIT`: verified binary already in cache/CAS;
/// 2. `SERVER_CACHE_TIER_LOCAL_HARDLINK`: verified local build/bundle binary
///    hardlinked (or copied cross-device) into the secure cache directory;
/// 3. `SERVER_CACHE_TIER_NEED_UPLOAD`: prompts A to upload via
///    `STREAM_KIND_BLOB` into `BlobPool.remoteServer` (resuming from
///    `partialOffset`).
final class ServerBinaryCacheResolver {
  ServerBinaryCacheResolver({
    required this.cacheDir,
    this.casStore,
    this.localBinaryCandidates = const {},
  });

  final Directory cacheDir;
  final CasBlobStore? casStore;

  /// Optional map of `'<version>/<platform>'` or `'<platform>'` -> local
  /// binary path (e.g. host B's own bundled or locally built `baocode-server`).
  final Map<String, String> localBinaryCandidates;

  static String binaryFileName(String platform) =>
      platform.startsWith('windows-')
      ? 'baocode-server-$platform.exe'
      : 'baocode-server-$platform';

  File cachedBinaryFile(String version, String platform) {
    if (!isSafeBrokerServerVersion(version)) {
      throw ArgumentError.value(version, 'version', 'unsafe version string');
    }
    if (!allowedServerPlatforms.contains(platform)) {
      throw ArgumentError.value(platform, 'platform', 'unsupported platform');
    }
    return File(p.join(cacheDir.path, version, binaryFileName(platform)));
  }

  Future<ServerCacheResolution> resolve({
    required String peerId,
    required String version,
    required String platform,
    String? expectedSha256,
  }) async {
    if (!isSafeBrokerServerVersion(version)) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Invalid server_version',
      );
    }
    if (!allowedServerPlatforms.contains(platform)) {
      throw V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_UNSUPPORTED,
        'Unsupported server platform: $platform',
      );
    }
    final normalizedExpected = expectedSha256?.trim().toLowerCase();
    if (normalizedExpected != null &&
        normalizedExpected.isNotEmpty &&
        !isValidSha256Hex(normalizedExpected)) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Invalid expected_sha256 digest',
      );
    }

    await cacheDir.create(recursive: true);
    final cached = cachedBinaryFile(version, platform);

    // Tier 1a: direct cache hit on disk.
    if (await cached.exists()) {
      final actual = await computeFileSha256Hex(cached);
      if (normalizedExpected == null ||
          normalizedExpected.isEmpty ||
          actual == normalizedExpected) {
        return ServerCacheResolution(
          tier: pb.ServerCacheTier.SERVER_CACHE_TIER_CACHE_HIT,
          binaryPath: cached.path,
          sha256Hex: actual,
        );
      }
      // Corrupted or mismatched cached artifact: remove and fall through.
      try {
        await cached.delete();
      } on FileSystemException {
        // Ignore deletion race.
      }
    }

    // Tier 1b: verified CAS entry already uploaded into BlobPool.remoteServer.
    final cas = casStore;
    if (cas != null &&
        normalizedExpected != null &&
        normalizedExpected.isNotEmpty) {
      await cas.init(cleanupExpired: false);
      final casFile = cas.blobFile(normalizedExpected);
      final meta = cas.lookupMeta(normalizedExpected);
      if (meta != null &&
          meta.pool == BlobPool.remoteServer &&
          await casFile.exists()) {
        final actual = await computeFileSha256Hex(casFile);
        if (actual == normalizedExpected) {
          await _installHardlinkOrCopy(casFile, cached);
          return ServerCacheResolution(
            tier: pb.ServerCacheTier.SERVER_CACHE_TIER_CACHE_HIT,
            binaryPath: cached.path,
            sha256Hex: actual,
          );
        }
      }
    }

    // Tier 2: local hardlink shortcut from host B's own build/bundle.
    final candidatePath =
        localBinaryCandidates['$version/$platform'] ??
        localBinaryCandidates[platform];
    if (candidatePath != null) {
      final candidate = File(candidatePath);
      if (await candidate.exists()) {
        final actual = await computeFileSha256Hex(candidate);
        if (normalizedExpected == null ||
            normalizedExpected.isEmpty ||
            actual == normalizedExpected) {
          await _installHardlinkOrCopy(candidate, cached);
          return ServerCacheResolution(
            tier: pb.ServerCacheTier.SERVER_CACHE_TIER_LOCAL_HARDLINK,
            binaryPath: cached.path,
            sha256Hex: actual,
          );
        }
      }
    }

    // Tier 3: upload required from peer A over STREAM_KIND_BLOB.
    var partialOffset = 0;
    if (cas != null &&
        normalizedExpected != null &&
        normalizedExpected.isNotEmpty) {
      await cas.init(cleanupExpired: false);
      partialOffset = await cas.partLength(peerId, normalizedExpected);
    }
    final existing = await _scanExistingVersions(platform);
    return ServerCacheResolution(
      tier: pb.ServerCacheTier.SERVER_CACHE_TIER_NEED_UPLOAD,
      partialOffset: partialOffset,
      existingVersions: existing,
    );
  }

  Future<void> _installHardlinkOrCopy(File source, File target) async {
    await target.parent.create(recursive: true);
    final tmp = File(
      '${target.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      if (await tmp.exists()) await tmp.delete();
      var linked = false;
      var needsChmod = false;
      if (!Platform.isWindows) {
        final srcStat = await source.stat();
        final srcMode = srcStat.mode & 0x1FF;
        // Only hardlink when the source already has strict 0755 mode so we
        // never mutate the original inode's permissions via chmod.
        if (srcMode == 0x1ED) {
          final result = await Process.run('ln', [source.path, tmp.path]);
          linked = result.exitCode == 0;
        }
      }
      if (!linked) {
        await source.copy(tmp.path);
        needsChmod = !Platform.isWindows;
      }
      if (needsChmod) {
        final absPath = p.normalize(p.absolute(tmp.path));
        if (!absPath.startsWith('/')) {
          throw FileSystemException(
            'Refusing chmod on non-absolute path',
            absPath,
          );
        }
        final args = Platform.isLinux
            ? ['--', '755', absPath]
            : ['755', absPath];
        final chmodResult = await Process.run('chmod', args);
        if (chmodResult.exitCode != 0) {
          throw FileSystemException(
            'chmod 755 failed (exit ${chmodResult.exitCode}): '
            '${chmodResult.stderr}',
            absPath,
          );
        }
      }
      await tmp.rename(target.path);
    } finally {
      if (await tmp.exists()) {
        try {
          await tmp.delete();
        } on FileSystemException {
          // Best-effort cleanup.
        }
      }
    }
  }

  Future<Map<String, String>> _scanExistingVersions(String platform) async {
    final found = <String, String>{};
    if (!await cacheDir.exists()) return found;
    final targetName = binaryFileName(platform);
    await for (final entity in cacheDir.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final version = p.basename(entity.path);
      if (!isSafeBrokerServerVersion(version)) continue;
      final candidate = File(p.join(entity.path, targetName));
      if (!await candidate.exists()) continue;
      try {
        found[version] = await computeFileSha256Hex(candidate);
      } on Object {
        // Ignore unreadable entries.
      }
    }
    return found;
  }
}

/// Live server session handle owned by [RemoteHostBroker].
abstract interface class RemoteBrokerSessionHandle {
  String get sessionId;
  String get serverVersion;
  int get rpcProtocolVersion;
  String get platform;
  String get homeDir;
  String get osVersion;
  bool get rawMuxActive;
  int? get muxPort;
  String? get muxToken;

  /// Opens a raw bidirectional JSON-RPC stream connected to this session's
  /// `baocode-server` daemon.
  Future<RemoteRpcChannel> openRpcChannel();

  /// Terminates the daemon and releases all owned resources.
  Future<void> close();
}

/// Raw byte-oriented JSON-RPC channel to a local `baocode-server` daemon.
final class RemoteRpcChannel {
  const RemoteRpcChannel({
    required this.incoming,
    required this.write,
    required this.close,
  });

  final Stream<Uint8List> incoming;
  final Future<void> Function(Uint8List data) write;
  final Future<void> Function() close;
}

/// Factory that launches or resumes a local `baocode-server` session for a
/// validated peer request.
typedef RemoteSessionLauncher = Future<RemoteBrokerSessionHandle> Function({
  required String peerId,
  required String sessionId,
  required String serverVersion,
  required String? binaryPath,
  required bool resume,
  required bool preferRawMux,
  required String projectRoot,
});

/// Reads `<port> <token>` from a `.mux` credential file, verifying strict
/// owner-only `0600` permissions on POSIX.
Future<({int port, String token})> readMuxCredentialsFile(String path) async {
  if (await FileSystemEntity.isLink(path)) {
    throw FileSystemException('Refusing symlink mux credential file', path);
  }
  final file = File(path);
  if (!await file.exists()) {
    throw FileSystemException('Mux credential file not found', path);
  }
  if (!Platform.isWindows) {
    final stat = await file.stat();
    if (stat.type == FileSystemEntityType.link) {
      throw FileSystemException('Refusing symlink mux credential file', path);
    }
    final mode = stat.mode & 0x1FF;
    if ((mode & 0x077) != 0) {
      throw FileSystemException(
        'Insecure permissions on mux credential file (expected 0600, '
        'got ${mode.toRadixString(8)})',
        path,
      );
    }
  }
  final raw = (await file.readAsString()).trim();
  final parts = raw.split(RegExp(r'\s+'));
  if (parts.length != 2) {
    throw const FormatException('Malformed .mux credentials file');
  }
  final port = int.tryParse(parts[0]);
  final token = parts[1];
  if (port == null || port <= 0 || port > 65535 || token.isEmpty) {
    throw const FormatException('Invalid port or token in .mux file');
  }
  return (port: port, token: token);
}

/// Default daemon-backed [RemoteBrokerSessionHandle] that launches a real
/// `baocode-server --daemon <id> --data <dataDir> --mux-port 0` process, reads
/// its `0600` `.mux` credentials without putting the token on argv or logs, and
/// connects to the session's local Unix socket.
final class ProcessBrokerSessionHandle implements RemoteBrokerSessionHandle {
  ProcessBrokerSessionHandle._({
    required this.sessionId,
    required this.serverVersion,
    required this.platform,
    required this.homeDir,
    required this.osVersion,
    required this.muxPort,
    required this.muxToken,
    required this._socketPath,
    required this._process,
  });

  @override
  final String sessionId;
  @override
  final String serverVersion;
  @override
  int get rpcProtocolVersion => 1;
  @override
  final String platform;
  @override
  final String homeDir;
  @override
  final String osVersion;
  @override
  final int? muxPort;
  @override
  final String? muxToken;
  @override
  bool get rawMuxActive => muxPort != null && muxToken != null;

  final String _socketPath;
  final Process? _process;
  final Set<Socket> _sockets = {};
  bool _closed = false;

  static Future<ProcessBrokerSessionHandle> start({
    required String sessionId,
    required String serverVersion,
    required String binaryPath,
    required String dataDir,
    required String runDir,
    required bool resume,
    required bool preferRawMux,
  }) async {
    if (!ServerSession.isValidId(sessionId)) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Process session id must be 8..64 lowercase hex characters',
      );
    }
    final home =
        Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        Directory.current.path;
    final session = ServerSession(
      id: sessionId,
      runDirectory: runDir,
      muxPort: preferRawMux ? 0 : null,
    );

    Process? proc;
    if (!resume) {
      await Directory(dataDir).create(recursive: true);
      await Directory(runDir).create(recursive: true);
      final args = [
        '--daemon',
        sessionId,
        '--run',
        runDir,
        '--data',
        dataDir,
        if (preferRawMux) ...['--mux-port', '0'],
      ];
      proc = await Process.start(
        binaryPath,
        args,
        mode: ProcessStartMode.detachedWithStdio,
      );
      // Drain child stdout/stderr continuously to prevent pipe-buffer deadlock.
      unawaited(proc.stdout.drain<void>().catchError((Object _) {}));
      unawaited(proc.stderr.drain<void>().catchError((Object _) {}));
    }

    final deadline = DateTime.now().add(const Duration(seconds: 15));
    String? boundSocket;
    while (boundSocket == null && DateTime.now().isBefore(deadline)) {
      for (final candidate in session.socketPaths) {
        if (await FileSystemEntity.type(candidate, followLinks: false) ==
            FileSystemEntityType.unixDomainSock) {
          boundSocket = candidate;
          break;
        }
      }
      if (boundSocket == null) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
    if (boundSocket == null) {
      proc?.kill();
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_SERVER_START_FAILED,
        'baocode-server daemon did not become ready in time',
      );
    }

    int? muxPort;
    String? muxToken;
    if (preferRawMux) {
      final muxDeadline = DateTime.now().add(const Duration(seconds: 5));
      while (DateTime.now().isBefore(muxDeadline)) {
        if (await File(session.muxPath).exists()) {
          final creds = await readMuxCredentialsFile(session.muxPath);
          muxPort = creds.port;
          muxToken = creds.token;
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    return ProcessBrokerSessionHandle._(
      sessionId: sessionId,
      serverVersion: serverVersion,
      platform: currentHostServerPlatform(),
      homeDir: home,
      osVersion: Platform.operatingSystemVersion,
      muxPort: muxPort,
      muxToken: muxToken,
      socketPath: boundSocket,
      process: proc,
    );
  }

  @override
  Future<RemoteRpcChannel> openRpcChannel() async {
    if (_closed) {
      throw const V3ClosedException('session closed');
    }
    final socket = await Socket.connect(
      InternetAddress(_socketPath, type: InternetAddressType.unix),
      0,
      timeout: const Duration(seconds: 5),
    );
    _sockets.add(socket);
    unawaited(
      socket.done
          .then<void>((_) {}, onError: (Object _) {})
          .whenComplete(() => _sockets.remove(socket)),
    );
    return RemoteRpcChannel(
      incoming: socket,
      write: (data) async {
        socket.add(data);
        await socket.flush();
      },
      close: () async {
        _sockets.remove(socket);
        socket.destroy();
      },
    );
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final proc = _process;
    if (proc == null) {
      // Resumed daemon handle: request graceful shutdown over the control
      // socket so close/revoke terminates the remote server cleanly.
      try {
        final sock = await Socket.connect(
          InternetAddress(_socketPath, type: InternetAddressType.unix),
          0,
          timeout: const Duration(seconds: 1),
        );
        unawaited(sock.done.then<void>((_) {}, onError: (Object _) {}));
        sock.add(
          utf8.encode(
            '${jsonEncode({'jsonrpc': '2.0', 'id': 1, 'method': RemoteProtocol.shutdown, 'params': {}})}\n',
          ),
        );
        await sock.flush().timeout(const Duration(seconds: 1));
        sock.destroy();
      } on Object {
        // Daemon may already be gone.
      }
    }
    for (final socket in [..._sockets]) {
      socket.destroy();
    }
    _sockets.clear();
    proc?.kill(ProcessSignal.sigterm);
  }
}

/// DNS lookup callback used by [RemoteHostBroker] for `remote.tunnel.connect`
/// SSRF validation (resolved ONCE before policy evaluation).
typedef BrokerDnsResolver = Future<List<InternetAddress>> Function(String host);

/// TCP dial callback used by [RemoteHostBroker] after validating concrete IP
/// address(es) against [AuthGuard]. Always receives the canonical validated IP.
typedef BrokerTunnelDialer = Future<Socket> Function(
  String canonicalIp,
  int port,
);

/// Resolves an allowlisted SSH jump alias to its concrete `(host, port)`.
typedef SshJumpEndpointResolver = Future<({String host, int port})?> Function(
  String alias,
  String? requestedHost,
  int requestedPort,
);

final class _ActiveBrokerSession {
  _ActiveBrokerSession({
    required this.peerId,
    required this.sessionId,
    required this.projectRoot,
    required this.handle,
  });

  final String peerId;
  final String sessionId;
  final String projectRoot;
  final RemoteBrokerSessionHandle handle;
  final Set<void Function()> teardownHooks = {};
  bool closed = false;

  Future<void> close() async {
    if (closed) return;
    closed = true;
    for (final hook in [...teardownHooks]) {
      hook();
    }
    teardownHooks.clear();
    await handle.close();
  }
}

final class _PendingSshJump {
  _PendingSshJump({
    required this.tunnelId,
    required this.peerId,
    required this.alias,
    required this.host,
    required this.port,
    required this.expiresAt,
  });

  final String tunnelId;
  final String peerId;
  final String alias;
  final String host;
  final int port;
  final DateTime expiresAt;
}

/// Host B side broker for `#1130` peer-to-peer remote desktop access (no SSH).
///
/// Mounts on a [V3Peer] to serve:
/// - `remote.openSession` (1-RTT + 3-tier server binary cache shortcut)
/// - `remote.closeSession`
/// - `remote.sshJump` (structural single-hop `max_hops == 1` only)
/// - `STREAM_KIND_RAW_TUNNEL` (`RawTunnelOpen` for PTY/Proc/TCP, plus
///   extension sub-streams for RPC, Blob, and approved SSH jump tunnels)
/// - `STREAM_KIND_BLOB` (restricted `BlobUploadPolicy`, `allowExecutable: true`
///   granted strictly to authorized `remote.host` peers in `BlobPool.remoteServer`)
///
/// Every request is gated by [AuthGuard], supports interactive escalation via
/// [onApprovalRequired], tracks active remote sessions in [activeTracker]
/// (#520), and tears down all sessions/streams immediately on [revokePeer].
final class RemoteHostBroker {
  RemoteHostBroker({
    required this.authGuard,
    required this.cacheResolver,
    required this.sessionLauncher,
    this.casStore,
    this.activeTracker,
    this.onApprovalRequired,
    this.fallbackRpcHandler,
    this.dnsResolver = InternetAddress.lookup,
    this.tunnelDialer,
    this.sshJumpResolver,
    this.maxServerUploadBytes = 256 * 1024 * 1024,
    this.sshJumpTokenTtl = const Duration(seconds: 30),
    this.rawTunnelHeaderTimeout = const Duration(seconds: 10),
    int Function()? clockMs,
    this.log,
  }) : _clockMs =
           clockMs ?? (() => DateTime.now().toUtc().millisecondsSinceEpoch) {
    _blobSession = casStore == null
        ? null
        : BlobTransferSession(
            store: casStore,
            uploadPolicyForPeer: (peerId) => _uploadPolicyForPeer(
              authGuard,
              peerId,
              maxServerUploadBytes,
              _nowMs(),
            ),
          );
    _unsubscribeRevocation = authGuard.store.addRevocationListener(
      _onPolicyRevoked,
    );
  }

  /// Maximum queued unconsumed SSH jump tickets retained at once.
  static const int maxPendingSshJumps = 128;

  /// Maximum single JSON-RPC line buffered while inferring #520 activity.
  static const int _maxActivityLineBytes = 1024 * 1024;

  final AuthGuard authGuard;
  final ServerBinaryCacheResolver cacheResolver;
  final RemoteSessionLauncher sessionLauncher;
  final CasBlobStore? casStore;
  final RemoteActiveSessionTracker? activeTracker;
  final BrokerApprovalHandler? onApprovalRequired;
  final V3RpcHandler? fallbackRpcHandler;
  final BrokerDnsResolver dnsResolver;
  final BrokerTunnelDialer? tunnelDialer;
  final SshJumpEndpointResolver? sshJumpResolver;
  final int maxServerUploadBytes;
  final Duration sshJumpTokenTtl;
  final Duration rawTunnelHeaderTimeout;
  final int Function() _clockMs;
  final void Function(String message)? log;

  late final BlobTransferSession? _blobSession;
  late final void Function() _unsubscribeRevocation;

  final Map<String, V3Peer> _attachedPeers = {};
  final Map<String, Map<String, _ActiveBrokerSession>> _sessionsByPeer = {};
  final Map<String, Set<void Function()>> _peerTeardownHooks = {};
  final Map<String, Set<void Function()>> _peerTcpTunnelHooks = {};
  final Map<String, Set<void Function()>> _peerSshJumpHooks = {};
  final Map<String, _PendingSshJump> _pendingSshJumps = {};
  bool _disposed = false;

  static final Random _rng = Random.secure();
  static final RegExp _sha256HexPattern = RegExp(r'^[0-9a-f]{64}$');
  static final RegExp _controlCharsPattern = RegExp(r'[\x00-\x1f\x7f]');

  int _nowMs() => _clockMs();

  void _evictExpiredSshJumps([DateTime? now]) {
    final current = now ?? DateTime.fromMillisecondsSinceEpoch(_nowMs());
    _pendingSshJumps.removeWhere((_, jump) => current.isAfter(jump.expiresAt));
  }

  static BlobUploadPolicy _uploadPolicyForPeer(
    AuthGuard guard,
    String peerId,
    int maxBytes,
    int nowMs,
  ) {
    final policy = guard.store.policyFor(peerId.toLowerCase());
    final grant = policy?.grants[MeshScope.remoteHost];
    final allowed =
        policy != null &&
        !policy.revoked &&
        grant != null &&
        grant.enabled &&
        !grant.isExpiredAt(nowMs);
    if (allowed) {
      return BlobUploadPolicy(
        allowedPools: const {BlobPool.remoteServer},
        defaultPool: BlobPool.remoteServer,
        allowExecutable: true,
        allowUnboundedPool: true,
        maxBlobSizeBytes: maxBytes,
      );
    }
    return const BlobUploadPolicy(
      allowedPools: {},
      allowExecutable: false,
      allowUnboundedPool: false,
      maxBlobSizeBytes: 0,
    );
  }

  void _say(String message) => log?.call(message);

  /// Creates and attaches a [V3Peer] wrapping [connection] for [peerId].
  ///
  /// When [peerId] is omitted, `connection.remote` is used as the
  /// authoritative authenticated peer identifier.
  V3Peer attachConnection(V3Connection connection, {String? peerId}) {
    final resolvedPeerId = (peerId ?? connection.remote).toLowerCase();
    late final V3Peer peer;
    peer = V3Peer(
      connection: connection,
      onRpc: (request) => handleRpc(resolvedPeerId, request),
      onRawTunnelStream: (stream) =>
          handleRawTunnelStream(resolvedPeerId, stream),
      onBlobStream: (stream) => handleBlobStream(resolvedPeerId, stream),
    );
    _attachedPeers[resolvedPeerId] = peer;
    unawaited(
      connection.closed.then((_) {
        if (!identical(_attachedPeers[resolvedPeerId], peer)) return;
        _attachedPeers.remove(resolvedPeerId);
        unawaited(_teardownPeer(resolvedPeerId, closePeer: false));
      }),
    );
    return peer;
  }

  void _onPolicyRevoked(PolicyChangedEvent event) {
    final peerId = event.peerDeviceId.toLowerCase();
    if (event.peerRevoked) {
      unawaited(revokePeer(peerId, reason: event.reason));
      return;
    }
    if (event.revokedCapabilities.contains(MeshScope.remoteTunnelConnect)) {
      _killScopeHooks(_peerTcpTunnelHooks, peerId);
    }
    if (event.revokedCapabilities.contains(MeshScope.remoteSshJump)) {
      _pendingSshJumps.removeWhere((_, jump) => jump.peerId == peerId);
      _killScopeHooks(_peerSshJumpHooks, peerId);
    }
    if (event.revokedCapabilities.contains(MeshScope.remoteHost)) {
      unawaited(_teardownPeer(peerId, closePeer: false));
    }
  }

  void _killScopeHooks(Map<String, Set<void Function()>> map, String peerId) {
    final hooks = map.remove(peerId);
    if (hooks == null) return;
    for (final hook in [...hooks]) {
      hook();
    }
    hooks.clear();
  }

  /// Immediately revokes [peerId] in [authGuard], tears down every active
  /// session, PTY, proc stream, TCP tunnel, SSH jump tunnel, and closes the
  /// underlying [V3Peer] connection.
  Future<void> revokePeer(String peerId, {String? reason}) async {
    final normalized = peerId.toLowerCase();
    final policy = authGuard.store.policyFor(normalized);
    if (policy == null || !policy.revoked) {
      authGuard.store.revoke(normalized, reason: reason ?? 'broker_revoke');
    }
    await _teardownPeer(normalized, closePeer: true);
  }

  Future<void> _teardownPeer(String peerId, {required bool closePeer}) async {
    final normalized = peerId.toLowerCase();
    _pendingSshJumps.removeWhere((_, jump) => jump.peerId == normalized);
    _killScopeHooks(_peerTcpTunnelHooks, normalized);
    _killScopeHooks(_peerSshJumpHooks, normalized);

    final hooks = _peerTeardownHooks.remove(normalized);
    if (hooks != null) {
      for (final hook in [...hooks]) {
        hook();
      }
      hooks.clear();
    }

    final sessions = _sessionsByPeer.remove(normalized);
    if (sessions != null) {
      for (final session in sessions.values) {
        await session.close();
      }
    }

    activeTracker?.removePeer(normalized);

    if (closePeer) {
      final peer = _attachedPeers.remove(normalized);
      if (peer != null && !peer.isClosed) {
        await peer.close();
      }
    }
  }

  void _registerPeerTeardown(String peerId, void Function() hook) {
    _peerTeardownHooks.putIfAbsent(peerId, () => {}).add(hook);
  }

  void _unregisterPeerTeardown(String peerId, void Function() hook) {
    final set = _peerTeardownHooks[peerId];
    if (set == null) return;
    set.remove(hook);
    if (set.isEmpty) _peerTeardownHooks.remove(peerId);
  }

  /// Handles an incoming `V3Peer` RPC request on behalf of [peerId].
  Future<Uint8List> handleRpc(String peerId, V3RpcRequest request) async {
    final normalizedPeer = peerId.toLowerCase();
    try {
      switch (request.method) {
        case RemoteBrokerMethods.openSession:
          final req = pb.RemoteOpenSessionRequest.fromBuffer(request.payload);
          final res = await handleOpenSession(normalizedPeer, req);
          return res.writeToBuffer();
        case RemoteBrokerMethods.closeSession:
          return await handleCloseSession(normalizedPeer, request.payload);
        case RemoteBrokerMethods.sshJump:
          final req = pb.SshJumpRequest.fromBuffer(request.payload);
          final res = await handleSshJump(normalizedPeer, req);
          return res.writeToBuffer();
        default:
          final fallback = fallbackRpcHandler;
          if (fallback != null) {
            return await fallback(request);
          }
          throw V3ProtocolException(
            pb.ErrorCode.ERROR_CODE_UNKNOWN_METHOD,
            'Unknown broker RPC method: ${request.method}',
          );
      }
    } on FormatException catch (error) {
      throw V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Malformed RPC payload: ${error.message}',
      );
    }
  }

  Future<AuthAllowed> _authorizeOrPrompt(
    String peerId,
    String scope, {
    Object? detail,
    int requiredMaxHops = 0,
  }) async {
    var decision = authGuard.authorize(
      peerId,
      scope,
      detail: detail,
      nowMs: _nowMs(),
    );
    if (decision is AuthAllowed) return decision;
    final denied = decision as PermissionRequired;
    if (denied.canPrompt && onApprovalRequired != null) {
      final approval = await onApprovalRequired!(
        BrokerApprovalRequest(
          peerId: peerId,
          scope: scope,
          detail: detail,
          reason: denied.reason,
        ),
      );
      if (approval.approved) {
        authGuard.store.grant(
          peerId,
          CapabilityGrant(
            scope: scope,
            duration: approval.duration,
            allowlist: approval.allowlist,
            maxHops: requiredMaxHops == 1 ? 1 : approval.maxHops,
            grantedAtMs: _nowMs(),
          ),
        );
        decision = authGuard.authorize(
          peerId,
          scope,
          detail: detail,
          nowMs: _nowMs(),
        );
        if (decision is AuthAllowed) return decision;
        final reDenied = decision as PermissionRequired;
        throw _permissionException(reDenied);
      }
    }
    throw _permissionException(denied);
  }

  V3ProtocolException _permissionException(PermissionRequired denied) {
    final code = denied.reason == 'peer_revoked'
        ? pb.ErrorCode.ERROR_CODE_REVOKED
        : pb.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED;
    return V3ProtocolException(
      code,
      denied.reason,
      requiredCapability: denied.scope,
      details: {'reason': denied.reason},
    );
  }

  /// Handles `remote.openSession` (1-RTT with 3-tier binary cache shortcut).
  Future<pb.RemoteOpenSessionResponse> handleOpenSession(
    String peerId,
    pb.RemoteOpenSessionRequest request,
  ) async {
    final sw = Stopwatch()..start();
    final normalizedPeer = peerId.toLowerCase();

    await _authorizeOrPrompt(
      normalizedPeer,
      MeshScope.remoteHost,
      detail: request.projectRoot.isEmpty ? null : request.projectRoot,
    );

    if (!isSafeBrokerSessionId(request.sessionId)) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Invalid session_id',
      );
    }

    final expectedShaHex = request.expectedSha256.isEmpty
        ? null
        : bytesToHexLower(request.expectedSha256);

    final resolution = await cacheResolver.resolve(
      peerId: normalizedPeer,
      version: request.serverVersion,
      platform: request.platform,
      expectedSha256: expectedShaHex,
    );

    if (resolution.tier == pb.ServerCacheTier.SERVER_CACHE_TIER_NEED_UPLOAD) {
      final response = pb.RemoteOpenSessionResponse(
        ready: false,
        cacheTier: pb.ServerCacheTier.SERVER_CACHE_TIER_NEED_UPLOAD,
        hostPlatform: currentHostServerPlatform(),
        partialOffset: pb.Int64(resolution.partialOffset),
        existingVersions: resolution.existingVersions.keys,
        brokerOpenUs: sw.elapsedMicroseconds,
      );
      for (final entry in resolution.existingVersions.entries) {
        response.existingVersionSha256[entry.key] = hexToBytes(entry.value);
      }
      return response;
    }

    final existing = _sessionsByPeer[normalizedPeer]?[request.sessionId];
    final _ActiveBrokerSession active;
    var resumed = false;
    if (existing != null && !existing.closed) {
      active = existing;
      resumed = true;
    } else {
      final handle = await sessionLauncher(
        peerId: normalizedPeer,
        sessionId: request.sessionId,
        serverVersion: request.serverVersion,
        binaryPath: resolution.binaryPath,
        resume: request.resume,
        preferRawMux: request.preferRawMux,
        projectRoot: request.projectRoot,
      );
      active = _ActiveBrokerSession(
        peerId: normalizedPeer,
        sessionId: request.sessionId,
        projectRoot: request.projectRoot,
        handle: handle,
      );
      // Verify the peer was not revoked while the server was launching.
      final postPolicy = authGuard.store.policyFor(normalizedPeer);
      if (postPolicy != null && postPolicy.revoked) {
        await active.close();
        throw const V3ProtocolException(
          pb.ErrorCode.ERROR_CODE_REVOKED,
          'peer_revoked',
          requiredCapability: MeshScope.remoteHost,
        );
      }
      _sessionsByPeer.putIfAbsent(normalizedPeer, () => {})[request.sessionId] =
          active;
    }

    activeTracker?.markActive(
      peerId: normalizedPeer,
      sessionId: request.sessionId,
      projectRoot: request.projectRoot,
      kind: RemoteActivityKind.spectating,
    );

    final handle = active.handle;
    return pb.RemoteOpenSessionResponse(
      ready: true,
      cacheTier: resolution.tier,
      hostPlatform: currentHostServerPlatform(),
      hello: pb.RemoteHello(
        serverVersion: handle.serverVersion,
        rpcProtocolVersion: handle.rpcProtocolVersion,
        platform: handle.platform,
        homeDir: handle.homeDir,
        osVersion: handle.osVersion,
        sessionId: handle.sessionId,
        resumed: resumed,
        caps: [
          'rpc',
          if (handle.rawMuxActive) 'raw_mux',
          'ssh_jump_single_hop',
        ],
        rawMuxActive: handle.rawMuxActive,
      ),
      brokerOpenUs: sw.elapsedMicroseconds,
    );
  }

  /// Handles `remote.closeSession`.
  Future<Uint8List> handleCloseSession(String peerId, Uint8List payload) async {
    final normalizedPeer = peerId.toLowerCase();
    final policy = authGuard.store.policyFor(normalizedPeer);
    if (policy != null && policy.revoked) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_REVOKED,
        'peer_revoked',
        requiredCapability: MeshScope.remoteHost,
      );
    }
    final decoded = jsonDecode(utf8.decode(payload));
    final sessionId = decoded is Map<String, Object?>
        ? (decoded['sessionId'] as String? ?? '')
        : '';
    if (sessionId.isEmpty) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'sessionId is required',
      );
    }
    final session = _sessionsByPeer[normalizedPeer]?.remove(sessionId);
    if (session != null) {
      await session.close();
    }
    activeTracker?.markInactive(normalizedPeer, sessionId: sessionId);
    return Uint8List.fromList(utf8.encode(jsonEncode({'ok': true})));
  }

  /// Handles `remote.sshJump` with strict structural single-hop enforcement
  /// (`max_hops == 1` only; rejects legacy `hop_count >= 1` and peer chaining).
  Future<pb.SshJumpResponse> handleSshJump(
    String peerId,
    pb.SshJumpRequest request,
  ) async {
    final normalizedPeer = peerId.toLowerCase();

    // Reject reserved field 4 (`hop_count`) if a peer tries to smuggle a hop
    // counter indicating multi-hop forwarding (any wire type).
    final hopField = request.unknownFields.getField(4);
    if (hopField != null) {
      final hasSmuggledHop =
          hopField.varints.any((v) => v.toInt() > 0) ||
          hopField.fixed32s.any((v) => v > 0) ||
          hopField.fixed64s.any((v) => v.toInt() > 0) ||
          hopField.lengthDelimited.any((b) => b.isNotEmpty) ||
          hopField.groups.isNotEmpty;
      if (hasSmuggledHop) {
        return pb.SshJumpResponse(
          ok: false,
          error: pb.ProtocolError(
            code: pb.ErrorCode.ERROR_CODE_HOP_LIMIT_EXCEEDED,
            message: 'Multi-hop ssh_jump is forbidden (max_hops = 1)',
          ),
        );
      }
    }

    final alias = request.targetAlias.trim();
    if (alias.isEmpty ||
        alias.startsWith('-') ||
        alias.contains(',') ||
        RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(alias)) {
      return pb.SshJumpResponse(
        ok: false,
        error: pb.ProtocolError(
          code: pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
          message: 'Invalid SSH jump target alias',
        ),
      );
    }

    final looksLikePeer =
        isValidDeviceId(alias.toLowerCase()) ||
        alias.toLowerCase().startsWith('baocode://') ||
        RemoteTarget.isPeer(alias) ||
        RemoteTarget.isPeer(request.targetHost) ||
        request.targetHost.toLowerCase().startsWith('baocode://');

    if (looksLikePeer) {
      return pb.SshJumpResponse(
        ok: false,
        error: pb.ProtocolError(
          code: pb.ErrorCode.ERROR_CODE_HOP_LIMIT_EXCEEDED,
          message: 'Chaining ssh_jump to another BaoCode peer is forbidden',
        ),
      );
    }

    try {
      await _authorizeOrPrompt(
        normalizedPeer,
        MeshScope.remoteSshJump,
        detail: SshJumpTarget(hostAlias: alias, isBaoCodePeer: false),
        requiredMaxHops: 1,
      );
    } on V3ProtocolException catch (error) {
      return pb.SshJumpResponse(ok: false, error: error.toProto());
    }

    String targetHost = request.targetHost.trim();
    int targetPort = request.targetPort;
    if (targetPort <= 0 || targetPort > 65535) {
      targetPort = 22;
    }

    if (sshJumpResolver != null) {
      final resolved = await sshJumpResolver!(alias, targetHost, targetPort);
      if (resolved == null) {
        return pb.SshJumpResponse(
          ok: false,
          error: pb.ProtocolError(
            code: pb.ErrorCode.ERROR_CODE_NOT_FOUND,
            message: 'Unknown SSH jump target alias: $alias',
          ),
        );
      }
      targetHost = resolved.host;
      targetPort = resolved.port;
    } else {
      if (targetHost.isEmpty) {
        return pb.SshJumpResponse(
          ok: false,
          error: pb.ProtocolError(
            code: pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
            message: 'SSH jump target host is required',
          ),
        );
      }
      // Without a host-curated alias resolver, enforce full SSRF /
      // remote.tunnel.connect policy on the peer-supplied targetHost/port.
      final resolvedIps = await _resolveOnce(targetHost);
      if (resolvedIps == null || resolvedIps.isEmpty) {
        return pb.SshJumpResponse(
          ok: false,
          error: pb.ProtocolError(
            code: pb.ErrorCode.ERROR_CODE_UNREACHABLE,
            message: 'Failed to resolve SSH jump host: $targetHost',
          ),
        );
      }
      final tunnelCheck = authGuard.authorize(
        normalizedPeer,
        MeshScope.remoteTunnelConnect,
        detail: TunnelTarget(
          host: targetHost,
          port: targetPort,
          resolvedIps: resolvedIps,
        ),
        nowMs: _nowMs(),
      );
      if (tunnelCheck is PermissionRequired) {
        return pb.SshJumpResponse(
          ok: false,
          error: _permissionException(tunnelCheck).toProto(),
        );
      }
      targetHost = (tunnelCheck as AuthAllowed).validatedIps.first;
    }

    // Also block unspecified / metadata / link-local targets even when
    // returned by a host-side resolver.
    final checkIps = await _resolveOnce(targetHost);
    if (checkIps == null || checkIps.isEmpty) {
      return pb.SshJumpResponse(
        ok: false,
        error: pb.ProtocolError(
          code: pb.ErrorCode.ERROR_CODE_UNREACHABLE,
          message: 'Failed to resolve SSH jump host: $targetHost',
        ),
      );
    }
    for (final rawIp in checkIps) {
      final parsed = ParsedIp.tryParse(rawIp);
      if (parsed == null ||
          parsed.isUnspecified ||
          parsed.isMetadataOrLinkLocal) {
        return pb.SshJumpResponse(
          ok: false,
          error: pb.ProtocolError(
            code: pb.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
            message: 'Blocked SSH jump target IP: $rawIp',
            requiredCapability: MeshScope.remoteSshJump,
          ),
        );
      }
    }

    final now = DateTime.fromMillisecondsSinceEpoch(_nowMs());
    _evictExpiredSshJumps(now);
    if (_pendingSshJumps.length >= maxPendingSshJumps) {
      return pb.SshJumpResponse(
        ok: false,
        error: pb.ProtocolError(
          code: pb.ErrorCode.ERROR_CODE_RATE_LIMITED,
          message: 'Too many pending SSH jump requests',
        ),
      );
    }

    final tunnelId = _randomHex(16);
    _pendingSshJumps[tunnelId] = _PendingSshJump(
      tunnelId: tunnelId,
      peerId: normalizedPeer,
      alias: alias,
      host: checkIps.first,
      port: targetPort,
      expiresAt: now.add(sshJumpTokenTtl),
    );
    return pb.SshJumpResponse(ok: true, tunnelId: tunnelId);
  }

  Future<List<String>?> _resolveOnce(String host) async {
    if (ParsedIp.tryParse(host) != null) return [host];
    try {
      final addresses = await dnsResolver(host);
      return [for (final addr in addresses) addr.address];
    } on Object {
      return null;
    }
  }

  /// Serves an incoming `STREAM_KIND_BLOB` stream via [BlobTransferSession].
  void handleBlobStream(String peerId, V3IncomingStream incoming) {
    final normalizedPeer = peerId.toLowerCase();
    final blobSession = _blobSession;
    if (blobSession == null || incoming is! V3IncomingRawStream) {
      incoming.reset();
      return;
    }
    final stream = incoming.stream;
    void kill() => stream.reset();
    _registerPeerTeardown(normalizedPeer, kill);
    final channel = V3RawBlobByteChannel(stream, prependStreamKind: true);
    unawaited(
      blobSession
          .serve(channel, peerId: normalizedPeer)
          .catchError((Object error) {
            _say('blob stream error for $normalizedPeer: $error');
            stream.reset();
          })
          .whenComplete(() => _unregisterPeerTeardown(normalizedPeer, kill)),
    );
  }

  /// Serves an incoming `STREAM_KIND_RAW_TUNNEL` stream.
  void handleRawTunnelStream(String peerId, V3IncomingStream incoming) {
    if (incoming is! V3IncomingRawStream) {
      incoming.reset();
      return;
    }
    unawaited(_serveRawTunnel(peerId.toLowerCase(), incoming.stream));
  }

  Future<void> _sendAck(V3RawStream stream, pb.RawTunnelAck ack) async {
    await stream.write(encodeLengthPrefixedFrame(ack.writeToBuffer()));
  }

  Future<void> _sendAckError(
    V3RawStream stream,
    pb.ErrorCode code,
    String message, {
    String requiredCapability = '',
  }) async {
    try {
      await _sendAck(
        stream,
        pb.RawTunnelAck(
          ok: false,
          error: pb.ProtocolError(
            code: code,
            message: message,
            requiredCapability: requiredCapability,
          ),
        ),
      );
      await stream.finish();
    } on Object {
      stream.reset();
    }
  }

  Future<void> _serveRawTunnel(String peerId, V3RawStream stream) async {
    final reader = V3RawStreamReader(stream);
    void kill() => stream.reset();
    _registerPeerTeardown(peerId, kill);
    try {
      final lenBytes = await reader
          .readExact(4)
          .timeout(rawTunnelHeaderTimeout);
      final marker = ByteData.sublistView(lenBytes).getUint32(0, Endian.big);

      if (marker == rawTunnelExtMarker) {
        final extKind = (await reader
            .readExact(1)
            .timeout(rawTunnelHeaderTimeout))[0];
        final metaLenBytes = await reader
            .readExact(4)
            .timeout(rawTunnelHeaderTimeout);
        final metaLen = ByteData.sublistView(metaLenBytes)
            .getUint32(0, Endian.big);
        if (metaLen > maxRawTunnelHeaderBytes) {
          throw FormatException('Extension header too large: $metaLen');
        }
        final metaRaw = await reader
            .readExact(metaLen)
            .timeout(rawTunnelHeaderTimeout);
        final meta = (jsonDecode(utf8.decode(metaRaw)) as Map)
            .cast<String, Object?>();
        switch (extKind) {
          case RawTunnelExtKind.rpc:
            await _serveRpcTunnel(peerId, stream, reader, meta);
          case RawTunnelExtKind.blob:
            await _serveBlobMuxTunnel(peerId, stream, reader, meta);
          case RawTunnelExtKind.sshJump:
            await _serveSshJumpTunnel(peerId, stream, reader, meta);
          default:
            await _sendAckError(
              stream,
              pb.ErrorCode.ERROR_CODE_UNSUPPORTED,
              'Unsupported raw tunnel extension kind: $extKind',
            );
        }
        return;
      }

      if (marker == 0 || marker > maxRawTunnelHeaderBytes) {
        throw FormatException('Invalid RawTunnelOpen header length: $marker');
      }
      final openBytes = await reader
          .readExact(marker)
          .timeout(rawTunnelHeaderTimeout);
      final open = pb.RawTunnelOpen.fromBuffer(openBytes);
      switch (open.whichOpen()) {
        case pb.RawTunnelOpen_Open.pty:
          await _servePtyTunnel(peerId, stream, reader, open.pty);
        case pb.RawTunnelOpen_Open.proc:
          await _serveProcTunnel(peerId, stream, reader, open.proc);
        case pb.RawTunnelOpen_Open.tunnel:
          await _serveTcpTunnel(peerId, stream, reader, open.tunnel);
        case pb.RawTunnelOpen_Open.notSet:
          await _sendAckError(
            stream,
            pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
            'RawTunnelOpen variant not set',
          );
      }
    } on V3ProtocolException catch (error) {
      await _sendAckError(
        stream,
        error.code,
        error.message,
        requiredCapability: error.requiredCapability,
      );
    } on Object catch (error) {
      _say('raw tunnel error for $peerId: $error');
      await _sendAckError(stream, pb.ErrorCode.ERROR_CODE_INTERNAL, '$error');
    } finally {
      _unregisterPeerTeardown(peerId, kill);
      await reader.cancel();
    }
  }

  _ActiveBrokerSession _requireSession(String peerId, String sessionId) {
    final session = _sessionsByPeer[peerId]?[sessionId];
    if (session == null || session.closed) {
      throw V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_SESSION_GONE,
        'Session not active: $sessionId',
      );
    }
    return session;
  }

  Future<void> _serveRpcTunnel(
    String peerId,
    V3RawStream stream,
    V3RawStreamReader reader,
    Map<String, Object?> meta,
  ) async {
    await _authorizeOrPrompt(peerId, MeshScope.remoteHost);
    final sessionId = meta['sessionId'] as String? ?? '';
    final session = _requireSession(peerId, sessionId);
    final rpcChannel = await session.handle.openRpcChannel();
    void kill() {
      unawaited(rpcChannel.close());
      stream.reset();
    }

    session.teardownHooks.add(kill);
    _registerPeerTeardown(peerId, kill);
    try {
      await _sendAck(stream, pb.RawTunnelAck(ok: true));
      reader.handoff();

      final done = Completer<void>();
      void finish() {
        if (!done.isCompleted) done.complete();
      }

      final activityBuf = StringBuffer();
      var droppingLongLine = false;
      void inspectActivity(Uint8List chunk) {
        if (activeTracker == null) return;
        final text = utf8.decode(chunk, allowMalformed: true);
        var start = 0;
        while (start < text.length) {
          final nl = text.indexOf('\n', start);
          if (nl < 0) {
            if (!droppingLongLine) {
              if (activityBuf.length + (text.length - start) >
                  _maxActivityLineBytes) {
                activityBuf.clear();
                droppingLongLine = true;
              } else {
                activityBuf.write(text.substring(start));
              }
            }
            break;
          }
          if (droppingLongLine) {
            droppingLongLine = false;
            start = nl + 1;
            continue;
          }
          activityBuf.write(text.substring(start, nl));
          final line = activityBuf.toString();
          activityBuf.clear();
          final inferred = _inferActivityFromRpcLine(line);
          if (inferred != null) {
            activeTracker!.markActive(
              peerId: peerId,
              sessionId: sessionId,
              projectRoot: session.projectRoot,
              kind: inferred,
            );
          }
          start = nl + 1;
        }
      }

      final toServer = reader.rest.listen(
        (chunk) {
          if (chunk.isEmpty) return;
          inspectActivity(chunk);
          unawaited(rpcChannel.write(chunk).catchError((Object _) => finish()));
        },
        onDone: finish,
        onError: (Object _) => finish(),
      );
      final toClient = rpcChannel.incoming.listen(
        (chunk) {
          if (chunk.isEmpty) return;
          unawaited(stream.write(chunk).catchError((Object _) => finish()));
        },
        onDone: () {
          unawaited(stream.finish().catchError((Object _) {}));
          finish();
        },
        onError: (Object _) => finish(),
      );
      await done.future;
      await toServer.cancel();
      await toClient.cancel();
    } finally {
      session.teardownHooks.remove(kill);
      _unregisterPeerTeardown(peerId, kill);
      await rpcChannel.close();
    }
  }

  RemoteActivityKind? _inferActivityFromRpcLine(String line) {
    if (line.isEmpty) return null;
    String? method;
    try {
      final decoded = jsonDecode(line);
      if (decoded is Map<String, Object?>) {
        final rawMethod = decoded['method'];
        if (rawMethod is String) method = rawMethod;
      }
    } on Object {
      // Ignore malformed lines; server JSON-RPC parser handles protocol errors.
      return null;
    }
    return switch (method) {
      RemoteProtocol.claudeStart ||
      RemoteProtocol.claudeAppend ||
      RemoteProtocol.ptyStart ||
      RemoteProtocol.ptyWrite => RemoteActivityKind.runningAgent,
      RemoteProtocol.fsWrite ||
      RemoteProtocol.fsWriteEncoded ||
      RemoteProtocol.fsWriteBytes ||
      RemoteProtocol.fsAppendBytes ||
      RemoteProtocol.fsCreate ||
      RemoteProtocol.fsDelete ||
      RemoteProtocol.fsRename ||
      RemoteProtocol.fsCopy ||
      RemoteProtocol.toolWrite ||
      RemoteProtocol.pluginWrite => RemoteActivityKind.writing,
      _ => null,
    };
  }

  Future<(Socket, Stream<Uint8List>)> _openMuxSocket(
    RemoteBrokerSessionHandle handle,
    String command,
  ) async {
    final port = handle.muxPort;
    final token = handle.muxToken;
    if (port == null || token == null) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_UNSUPPORTED,
        'Server mux is not active for this session',
      );
    }
    final socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      port,
      timeout: const Duration(seconds: 5),
    );
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } on Object {
      // Best-effort.
    }
    unawaited(socket.done.then<void>((_) {}, onError: (Object _) {}));
    // Never log or expose the mux bearer token.
    socket.add(utf8.encode('$token $command\n'));
    await socket.flush();

    final controller = StreamController<Uint8List>();
    final headerBuf = BytesBuilder(copy: false);
    final headerReady = Completer<String>();
    var handedOff = false;
    final sub = socket.listen(
      (chunk) {
        if (handedOff) {
          if (!controller.isClosed) controller.add(chunk);
          return;
        }
        headerBuf.add(chunk);
        final all = headerBuf.takeBytes();
        final nl = all.indexOf(0x0A);
        if (nl < 0) {
          if (all.length > MuxProtocol.maxHeaderBytes) {
            if (!headerReady.isCompleted) {
              headerReady.completeError(
                const FormatException('Mux response line too long'),
              );
            }
            socket.destroy();
            return;
          }
          headerBuf.add(all);
          return;
        }
        if (nl > MuxProtocol.maxHeaderBytes) {
          if (!headerReady.isCompleted) {
            headerReady.completeError(
              const FormatException('Mux response line too long'),
            );
          }
          socket.destroy();
          return;
        }
        final end = (nl > 0 && all[nl - 1] == 0x0D) ? nl - 1 : nl;
        final line = utf8.decode(Uint8List.sublistView(all, 0, end));
        handedOff = true;
        if (!headerReady.isCompleted) headerReady.complete(line);
        if (nl + 1 < all.length && !controller.isClosed) {
          controller.add(
            Uint8List.fromList(Uint8List.sublistView(all, nl + 1)),
          );
        }
      },
      onError: (Object error) {
        if (!headerReady.isCompleted) headerReady.completeError(error);
        if (!controller.isClosed) controller.addError(error);
      },
      onDone: () {
        if (!headerReady.isCompleted) {
          headerReady.completeError(
            const FormatException('Mux socket closed before response'),
          );
        }
        if (!controller.isClosed) unawaited(controller.close());
      },
    );

    controller.onCancel = sub.cancel;

    try {
      final reply = await headerReady.future.timeout(
        const Duration(seconds: 5),
      );
      if (reply != 'OK' && !reply.startsWith('OK ')) {
        throw V3ProtocolException(pb.ErrorCode.ERROR_CODE_INTERNAL, reply);
      }
      return (socket, controller.stream);
    } on Object {
      await sub.cancel();
      socket.destroy();
      rethrow;
    }
  }

  Future<void> _servePtyTunnel(
    String peerId,
    V3RawStream stream,
    V3RawStreamReader reader,
    pb.RawPtyHeader header,
  ) async {
    await _authorizeOrPrompt(peerId, MeshScope.remoteHost);
    final session = _requireSession(peerId, header.sessionId);
    final ptyId = int.tryParse(header.ptyId);
    if (ptyId == null) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Invalid pty_id',
      );
    }
    final (socket, muxIncoming) = await _openMuxSocket(
      session.handle,
      '${MuxProtocol.kindPty} $ptyId',
    );
    activeTracker?.markActive(
      peerId: peerId,
      sessionId: header.sessionId,
      projectRoot: session.projectRoot,
      kind: RemoteActivityKind.runningAgent,
    );
    await _bridgeSocketAndStream(
      peerId: peerId,
      session: session,
      stream: stream,
      reader: reader,
      socket: socket,
      socketIncoming: muxIncoming,
      ack: pb.RawTunnelAck(ok: true),
    );
  }

  Future<void> _serveProcTunnel(
    String peerId,
    V3RawStream stream,
    V3RawStreamReader reader,
    pb.RawProcHeader header,
  ) async {
    await _authorizeOrPrompt(peerId, MeshScope.remoteHost);
    final session = _requireSession(peerId, header.sessionId);
    final procId = int.tryParse(header.procId);
    if (procId == null) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Invalid proc_id',
      );
    }
    final (socket, muxIncoming) = await _openMuxSocket(
      session.handle,
      '${MuxProtocol.kindProc} $procId',
    );
    await _bridgeSocketAndStream(
      peerId: peerId,
      session: session,
      stream: stream,
      reader: reader,
      socket: socket,
      socketIncoming: muxIncoming,
      ack: pb.RawTunnelAck(ok: true),
    );
  }

  Future<void> _serveTcpTunnel(
    String peerId,
    V3RawStream stream,
    V3RawStreamReader reader,
    pb.RawTunnelHeader header,
  ) async {
    if (header.mode == pb.RawTunnelHeader_Mode.MODE_ACCEPT_LISTENER) {
      await _authorizeOrPrompt(peerId, MeshScope.remoteHost);
      final session = _requireSession(peerId, header.sessionId);
      final parts = header.listenerId.split(':');
      final listenerId = parts.length == 2 ? int.tryParse(parts[0]) : null;
      final connId = parts.length == 2 ? int.tryParse(parts[1]) : null;
      if (listenerId == null || connId == null) {
        throw const V3ProtocolException(
          pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
          'listener_id must be "<listenerId>:<connId>"',
        );
      }
      final (socket, muxIncoming) = await _openMuxSocket(
        session.handle,
        '${MuxProtocol.kindTunnel} ${MuxProtocol.tunnelClaim} '
        '$listenerId $connId',
      );
      await _bridgeSocketAndStream(
        peerId: peerId,
        session: session,
        stream: stream,
        reader: reader,
        socket: socket,
        socketIncoming: muxIncoming,
        ack: pb.RawTunnelAck(ok: true),
      );
      return;
    }

    if (header.mode != pb.RawTunnelHeader_Mode.MODE_CONNECT) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Unsupported RawTunnelHeader mode',
      );
    }

    final host = header.targetHost.trim();
    final port = header.targetPort;
    if (host.isEmpty || port <= 0 || port > 65535) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Invalid tunnel target host or port',
      );
    }

    // Anti-DNS-rebinding: resolve hostname ONCE before AuthGuard evaluation,
    // and dial the validated canonical IP directly.
    final List<String> resolvedIps;
    if (ParsedIp.tryParse(host) != null) {
      resolvedIps = [host];
    } else {
      final addresses = await dnsResolver(host);
      resolvedIps = [for (final addr in addresses) addr.address];
      if (resolvedIps.isEmpty) {
        throw V3ProtocolException(
          pb.ErrorCode.ERROR_CODE_UNREACHABLE,
          'Failed to resolve tunnel host: $host',
        );
      }
    }

    final allowed = await _authorizeOrPrompt(
      peerId,
      MeshScope.remoteTunnelConnect,
      detail: TunnelTarget(host: host, port: port, resolvedIps: resolvedIps),
    );
    if (allowed.validatedIps.isEmpty) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
        'No validated IP address returned by AuthGuard',
        requiredCapability: MeshScope.remoteTunnelConnect,
      );
    }
    final canonicalIp = allowed.validatedIps.first;
    final dial =
        tunnelDialer ??
        ((String ip, int p) => Socket.connect(
          InternetAddress(ip),
          p,
          timeout: const Duration(seconds: 10),
        ));
    final socket = await dial(canonicalIp, port);
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } on Object {
      // Best-effort.
    }
    final session = _sessionsByPeer[peerId]?[header.sessionId];
    await _bridgeSocketAndStream(
      peerId: peerId,
      session: session,
      stream: stream,
      reader: reader,
      socket: socket,
      socketIncoming: socket,
      ack: pb.RawTunnelAck(ok: true, boundAddr: '$canonicalIp:$port'),
      scopeHooks: _peerTcpTunnelHooks,
    );
  }

  Future<void> _serveBlobMuxTunnel(
    String peerId,
    V3RawStream stream,
    V3RawStreamReader reader,
    Map<String, Object?> meta,
  ) async {
    await _authorizeOrPrompt(peerId, MeshScope.remoteHost);
    final sessionId = meta['sessionId'] as String? ?? '';
    final session = _requireSession(peerId, sessionId);
    final op = meta['op'];
    final rawPath = meta['path'];
    final rawOffset = meta['offset'];
    final rawLength = meta['length'];

    if (op is! String ||
        rawPath is! String ||
        rawPath.isEmpty ||
        _controlCharsPattern.hasMatch(rawPath)) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Invalid blob mux op or path',
      );
    }
    if (rawOffset is! int || rawOffset < 0) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Invalid blob mux offset',
      );
    }
    if (rawLength is! int) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Invalid blob mux length',
      );
    }
    final encodedPath = MuxProtocol.encodePath(rawPath);

    final String command;
    if (op == MuxProtocol.blobRead) {
      if (rawLength < -1) {
        throw const V3ProtocolException(
          pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
          'Invalid blob read length',
        );
      }
      command =
          '${MuxProtocol.kindBlob} ${MuxProtocol.blobRead} '
          '$encodedPath $rawOffset $rawLength';
    } else if (op == MuxProtocol.blobWrite) {
      if (rawLength < 0) {
        throw const V3ProtocolException(
          pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
          'Invalid blob write length',
        );
      }
      final rawExpectedSha = meta['expectedSha256'];
      final String expectedSha;
      if (rawExpectedSha == null) {
        expectedSha = '-';
      } else if (rawExpectedSha is String &&
          (rawExpectedSha == '-' ||
              _sha256HexPattern.hasMatch(rawExpectedSha))) {
        expectedSha = rawExpectedSha;
      } else {
        throw const V3ProtocolException(
          pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
          'Invalid expectedSha256 for blob write',
        );
      }
      command =
          '${MuxProtocol.kindBlob} ${MuxProtocol.blobWrite} '
          '$encodedPath $rawOffset $rawLength $expectedSha';
    } else {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        'Unsupported blob mux operation',
      );
    }

    final port = session.handle.muxPort;
    final token = session.handle.muxToken;
    if (port == null || token == null) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_UNSUPPORTED,
        'Server mux is not active for this session',
      );
    }
    final socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      port,
      timeout: const Duration(seconds: 5),
    );
    unawaited(socket.done.then<void>((_) {}, onError: (Object _) {}));
    socket.add(utf8.encode('$token $command\n'));
    await socket.flush();
    // Forward raw ServerMux reply header line(s) + body directly to the client.
    await _bridgeSocketAndStream(
      peerId: peerId,
      session: session,
      stream: stream,
      reader: reader,
      socket: socket,
      socketIncoming: socket,
      ack: pb.RawTunnelAck(ok: true),
    );
  }

  Future<void> _serveSshJumpTunnel(
    String peerId,
    V3RawStream stream,
    V3RawStreamReader reader,
    Map<String, Object?> meta,
  ) async {
    final now = DateTime.fromMillisecondsSinceEpoch(_nowMs());
    _evictExpiredSshJumps(now);

    final tunnelId = meta['tunnelId'] as String? ?? '';
    // Peek BEFORE removing so an unauthorized peer cannot probe and delete
    // another peer's valid ticket.
    final pending = _pendingSshJumps[tunnelId];
    if (pending == null || pending.peerId != peerId) {
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
        'Invalid or expired SSH jump tunnel token',
        requiredCapability: MeshScope.remoteSshJump,
      );
    }
    if (now.isAfter(pending.expiresAt)) {
      _pendingSshJumps.remove(tunnelId);
      throw const V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
        'Invalid or expired SSH jump tunnel token',
        requiredCapability: MeshScope.remoteSshJump,
      );
    }
    _pendingSshJumps.remove(tunnelId);

    // Re-check policy at stream open time in case revoked or expired after RPC
    // approval.
    final recheck = authGuard.authorize(
      peerId,
      MeshScope.remoteSshJump,
      detail: SshJumpTarget(hostAlias: pending.alias, isBaoCodePeer: false),
      nowMs: _nowMs(),
    );
    if (recheck is PermissionRequired) {
      throw _permissionException(recheck);
    }

    final resolvedIps = await _resolveOnce(pending.host);
    if (resolvedIps == null || resolvedIps.isEmpty) {
      throw V3ProtocolException(
        pb.ErrorCode.ERROR_CODE_UNREACHABLE,
        'Failed to resolve SSH jump host: ${pending.host}',
      );
    }
    for (final rawIp in resolvedIps) {
      final parsed = ParsedIp.tryParse(rawIp);
      if (parsed == null ||
          parsed.isUnspecified ||
          parsed.isMetadataOrLinkLocal) {
        throw V3ProtocolException(
          pb.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
          'Blocked SSH jump target IP: $rawIp',
          requiredCapability: MeshScope.remoteSshJump,
        );
      }
    }
    if (sshJumpResolver == null) {
      final tunnelCheck = authGuard.authorize(
        peerId,
        MeshScope.remoteTunnelConnect,
        detail: TunnelTarget(
          host: pending.host,
          port: pending.port,
          resolvedIps: resolvedIps,
        ),
        nowMs: _nowMs(),
      );
      if (tunnelCheck is PermissionRequired) {
        throw _permissionException(tunnelCheck);
      }
    }
    final canonicalIp = resolvedIps.first;
    final dial =
        tunnelDialer ??
        ((String ip, int p) => Socket.connect(
          InternetAddress(ip),
          p,
          timeout: const Duration(seconds: 10),
        ));
    final socket = await dial(canonicalIp, pending.port);
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } on Object {
      // Best-effort.
    }
    await _bridgeSocketAndStream(
      peerId: peerId,
      session: null,
      stream: stream,
      reader: reader,
      socket: socket,
      socketIncoming: socket,
      ack: pb.RawTunnelAck(ok: true, boundAddr: '$canonicalIp:${pending.port}'),
      scopeHooks: _peerSshJumpHooks,
    );
  }

  Future<void> _bridgeSocketAndStream({
    required String peerId,
    required _ActiveBrokerSession? session,
    required V3RawStream stream,
    required V3RawStreamReader reader,
    required Socket socket,
    required Stream<Uint8List> socketIncoming,
    required pb.RawTunnelAck ack,
    Map<String, Set<void Function()>>? scopeHooks,
  }) async {
    final done = Completer<void>();
    var streamHalfDone = false;
    var socketHalfDone = false;
    var aborted = false;

    void finish() {
      if (!done.isCompleted) done.complete();
    }

    void kill() {
      aborted = true;
      socket.destroy();
      stream.reset();
      finish();
    }

    session?.teardownHooks.add(kill);
    _registerPeerTeardown(peerId, kill);
    scopeHooks?.putIfAbsent(peerId, () => {}).add(kill);
    unawaited(socket.done.then<void>((_) {}, onError: (Object _) {}));

    try {
      await _sendAck(stream, ack);
      reader.handoff();

      final toSocket = reader.rest.listen(
        (chunk) {
          if (aborted || chunk.isEmpty) return;
          try {
            socket.add(chunk);
          } on Object {
            finish();
          }
        },
        onDone: () {
          streamHalfDone = true;
          if (aborted) return;
          unawaited(
            socket.flush().catchError((Object _) {}).then((_) async {
              await socket.close().catchError((Object _) {});
              if (socketHalfDone) finish();
            }),
          );
        },
        onError: (Object _) {
          aborted = true;
          finish();
        },
      );

      final toStream = socketIncoming.listen(
        (chunk) {
          if (aborted || chunk.isEmpty) return;
          unawaited(stream.write(chunk).catchError((Object _) => finish()));
        },
        onDone: () {
          socketHalfDone = true;
          if (aborted) return;
          unawaited(
            stream.finish().catchError((Object _) {}).then((_) {
              if (streamHalfDone) finish();
            }),
          );
        },
        onError: (Object _) {
          aborted = true;
          finish();
        },
      );

      await done.future;
      await toSocket.cancel();
      await toStream.cancel();
    } finally {
      session?.teardownHooks.remove(kill);
      _unregisterPeerTeardown(peerId, kill);
      final set = scopeHooks?[peerId];
      if (set != null) {
        set.remove(kill);
        if (set.isEmpty) scopeHooks!.remove(peerId);
      }
      socket.destroy();
    }
  }

  static String _randomHex(int byteCount) =>
      bytesToHexLower([for (var i = 0; i < byteCount; i++) _rng.nextInt(256)]);

  /// Tears down all attached peers, sessions, and listeners.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _unsubscribeRevocation();
    final peers = {
      ..._attachedPeers.keys,
      ..._sessionsByPeer.keys,
      ..._peerTeardownHooks.keys,
    };
    for (final peerId in peers) {
      await _teardownPeer(peerId, closePeer: true);
    }
    _pendingSshJumps.clear();
  }
}

/// Convenience helper for host B tests/runtime: creates a [TcpMuxClient] bound
/// to an active [RemoteBrokerSessionHandle].
TcpMuxClient? muxClientForHandle(RemoteBrokerSessionHandle handle) {
  final port = handle.muxPort;
  final token = handle.muxToken;
  if (port == null || token == null) return null;
  return TcpMuxClient(port: port, token: token);
}
