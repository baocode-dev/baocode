import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:test/test.dart';

class _CachedDownloadableBinaries
    implements
        GzippedRemoteServerBinaries,
        DownloadableRemoteServerBinaries,
        CachedRemoteServerBinaries {
  _CachedDownloadableBinaries(
    this.version,
    this.files,
    this.downloads, {
    required this.cached,
  });

  @override
  final String version;
  final Map<String, List<int>> files;
  final Map<String, RemoteServerDownload> downloads;
  final Set<String> cached;
  final gzippedReads = <String>[];

  @override
  RemoteServerDownload? downloadFor(String platform) => downloads[platform];

  @override
  Future<bool> hasCached(String platform) async => cached.contains(platform);

  @override
  Future<List<int>?> read(String platform) async => files[platform];

  @override
  Future<List<int>?> readGzipped(String platform) async {
    gzippedReads.add(platform);
    final raw = files[platform];
    return raw == null ? null : gzip.encode(raw);
  }
}

class _FakeBootstrapProcess implements Process {
  _FakeBootstrapProcess() {
    final controller = StreamController<List<int>>(sync: true);
    controller.stream.listen(_onBytes);
    stdin = IOSink(controller.sink);
  }

  final _stdout = StreamController<List<int>>();
  final _stderr = StreamController<List<int>>();
  final _exit = Completer<int>();
  final _buf = <int>[];
  final lines = <String>[];
  int expectRaw = 0;
  final payload = <int>[];
  void Function(String line)? onLine;
  void Function()? onPayload;

  void _onBytes(List<int> data) {
    var i = 0;
    while (i < data.length) {
      if (expectRaw > 0) {
        final take = (data.length - i) < expectRaw
            ? (data.length - i)
            : expectRaw;
        payload.addAll(data.sublist(i, i + take));
        i += take;
        expectRaw -= take;
        if (expectRaw == 0) onPayload?.call();
        continue;
      }
      final nl = data.indexOf(0x0A, i);
      if (nl < 0) {
        _buf.addAll(data.sublist(i));
        return;
      }
      _buf.addAll(data.sublist(i, nl));
      i = nl + 1;
      final line = utf8.decode(_buf, allowMalformed: true);
      _buf.clear();
      lines.add(line);
      onLine?.call(line);
    }
  }

  void emitStdout(String line) {
    if (!_stdout.isClosed) _stdout.add(utf8.encode('$line\n'));
  }

  void finish([int code = 0]) {
    if (!_stdout.isClosed) unawaited(_stdout.close());
    if (!_stderr.isClosed) unawaited(_stderr.close());
    if (!_exit.isCompleted) _exit.complete(code);
  }

  @override
  Future<int> get exitCode => _exit.future;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    finish(0);
    return true;
  }

  @override
  int get pid => 12345;
  @override
  late final IOSink stdin;
  @override
  Stream<List<int>> get stderr => _stderr.stream;
  @override
  Stream<List<int>> get stdout => _stdout.stream;
}

Future<SshConnection> _runScenario({
  required _CachedDownloadableBinaries binaries,
  required bool offlineOnly,
  required List<String> seenModes,
}) async {
  final launcher = SshLauncher(
    ssh: '/usr/bin/ssh',
    binaries: binaries,
    offlineOnly: offlineOnly,
    useDynamicForward: false,
    allowLoopbackHttpDownload: true,
    start: (exe, args, {environment}) async {
      if (args.isNotEmpty && args.first == '-G') {
        final proc = _FakeBootstrapProcess();
        scheduleMicrotask(() {
          proc.emitStdout('hostname airgapped-box\nport 22');
          proc.finish(0);
        });
        return proc;
      }
      final proc = _FakeBootstrapProcess();
      var phase = 0;
      proc.onLine = (line) {
        if (phase == 0) {
          phase = 1;
          proc.emitStdout('BAOCODE-PROBE Linux x86_64');
          proc.emitStdout('BAOCODE-GZIP');
          proc.emitStdout('BAOCODE-HEADC');
          proc.emitStdout('BAOCODE-NEED');
          return;
        }
        if (line.startsWith('url ') || line.startsWith('gz ')) {
          seenModes.add(line);
          if (line.startsWith('url ')) {
            proc.emitStdout('BAOCODE-FALLBACK no_network');
          } else {
            proc.expectRaw = int.parse(line.split(' ')[1]);
            proc.onPayload = () {
              proc.emitStdout('BAOCODE-READY');
              proc.emitStdout('H0');
            };
            proc.emitStdout('BAOCODE-SEND');
          }
          return;
        }
        if (line.startsWith(':')) {
          final msg = jsonDecode(line.substring(1)) as Map<String, Object?>;
          final method = msg['method'];
          final id = msg['id'];
          if (method == RemoteProtocol.initialize && id != null) {
            proc.emitStdout(
              ':${jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': RemoteHello(protocol: RemoteProtocol.version, version: binaries.version, platform: const RemotePlatform('linux', 'x64'), pid: 99, home: '/home/dev', dataDir: '/home/dev/.baocode-server/data').toJson()})}',
            );
          } else if (method == RemoteProtocol.shutdown && id != null) {
            proc.emitStdout(
              ':${jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': null})}',
            );
            proc.finish(0);
          }
        }
      };
      return proc;
    },
  );
  return launcher.connect(SshTarget.parse('airgapped-box'));
}

void main() {
  final raw = utf8.encode('fake-linux-x64-server-binary');
  final gz = gzip.encode(raw);
  final download = RemoteServerDownload(
    url: Uri.parse('https://dl.baocode.dev/releases/remote/v1/server.gz'),
    size: gz.length,
    sha256: '${crypto.sha256.convert(gz)}',
  );

  test(
    'offlineOnly skips remote curl/wget url probe and uploads directly',
    () async {
      final bins = _CachedDownloadableBinaries(
        '1.0.0-offline',
        {'linux-x64': raw},
        {'linux-x64': download},
        cached: {},
      );
      final modes = <String>[];
      final conn = await _runScenario(
        binaries: bins,
        offlineOnly: true,
        seenModes: modes,
      );
      await conn.close();

      expect(modes.any((m) => m.startsWith('url ')), isFalse);
      expect(modes.any((m) => m.startsWith('gz ')), isTrue);
      expect(bins.gzippedReads, ['linux-x64']);
    },
  );

  test(
    'cached local build skips remote curl/wget probe even when online',
    () async {
      final bins = _CachedDownloadableBinaries(
        '1.0.0-cached',
        {'linux-x64': raw},
        {'linux-x64': download},
        cached: {'linux-x64'},
      );
      final modes = <String>[];
      final conn = await _runScenario(
        binaries: bins,
        offlineOnly: false,
        seenModes: modes,
      );
      await conn.close();

      expect(modes.any((m) => m.startsWith('url ')), isFalse);
      expect(modes.any((m) => m.startsWith('gz ')), isTrue);
    },
  );

  test(
    'uncached build with offlineOnly=false still attempts direct download',
    () async {
      final bins = _CachedDownloadableBinaries(
        '1.0.0-online',
        {'linux-x64': raw},
        {'linux-x64': download},
        cached: {},
      );
      final modes = <String>[];
      final conn = await _runScenario(
        binaries: bins,
        offlineOnly: false,
        seenModes: modes,
      );
      await conn.close();

      expect(modes.any((m) => m.startsWith('url ')), isTrue);
      expect(modes.any((m) => m.startsWith('gz ')), isTrue);
    },
  );
}
