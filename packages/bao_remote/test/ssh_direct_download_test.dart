import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:test/test.dart';

class _FakeBinaries implements RemoteServerBinaries {
  _FakeBinaries(this.version, this.files);

  @override
  final String version;
  final Map<String, List<int>> files;
  final reads = <String>[];

  @override
  Future<List<int>?> read(String platform) async {
    reads.add(platform);
    return files[platform];
  }
}

class _FakeDownloadableBinaries
    implements GzippedRemoteServerBinaries, DownloadableRemoteServerBinaries {
  _FakeDownloadableBinaries(this.version, this.files, this.downloads);

  @override
  final String version;
  final Map<String, List<int>> files;
  final Map<String, RemoteServerDownload> downloads;
  final reads = <String>[];
  final gzippedReads = <String>[];

  @override
  RemoteServerDownload? downloadFor(String platform) => downloads[platform];

  @override
  Future<List<int>?> read(String platform) async {
    reads.add(platform);
    return files[platform];
  }

  @override
  Future<List<int>?> readGzipped(String platform) async {
    gzippedReads.add(platform);
    final raw = files[platform];
    return raw == null ? null : gzip.encode(raw);
  }
}

/// Interactive fake [Process] that captures raw stdin bytes and lets the test
/// drive bootstrap lines + JSON-RPC `initialize` / `shutdown`.
class _ScriptedProcess implements Process {
  _ScriptedProcess() {
    final stdinController = StreamController<List<int>>(sync: true);
    stdinController.stream.listen(_onBytes);
    stdin = IOSink(stdinController.sink);
  }

  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final StreamController<List<int>> _stderr = StreamController<List<int>>();
  final Completer<int> _exitCode = Completer<int>();
  final List<int> _buffer = [];
  bool _closed = false;

  /// When > 0, incoming stdin bytes are routed to [receivedPayload] instead of
  /// line-splitting until that many raw payload bytes have arrived.
  int expectRawBytes = 0;
  final List<int> receivedPayload = [];
  void Function()? onPayloadComplete;
  void Function(String line)? onLine;

  void _onBytes(List<int> data) {
    var offset = 0;
    while (offset < data.length) {
      if (expectRawBytes > 0) {
        final take = (data.length - offset) < expectRawBytes
            ? (data.length - offset)
            : expectRawBytes;
        receivedPayload.addAll(data.sublist(offset, offset + take));
        offset += take;
        expectRawBytes -= take;
        if (expectRawBytes == 0) {
          onPayloadComplete?.call();
        }
        continue;
      }
      final nl = data.indexOf(0x0A, offset);
      if (nl < 0) {
        _buffer.addAll(data.sublist(offset));
        return;
      }
      _buffer.addAll(data.sublist(offset, nl));
      offset = nl + 1;
      var line = utf8.decode(_buffer, allowMalformed: true);
      _buffer.clear();
      if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
      onLine?.call(line);
    }
  }

  void sendStdout(String text) {
    if (!_closed) _stdout.add(utf8.encode(text));
  }

  void drop({int code = 0}) {
    if (_closed) return;
    _closed = true;
    unawaited(_stdout.close());
    unawaited(_stderr.close());
    if (!_exitCode.isCompleted) _exitCode.complete(code);
  }

  @override
  late final IOSink stdin;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Future<int> get exitCode => _exitCode.future;

  @override
  int get pid => 4242;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    drop(code: -1);
    return true;
  }
}

_ScriptedProcess _oneShot(int code, {String stdout = ''}) {
  final p = _ScriptedProcess();
  if (stdout.isNotEmpty) p.sendStdout(stdout);
  p.drop(code: code);
  return p;
}

void _handleRpcLine(_ScriptedProcess process, String line) {
  if (!line.startsWith(':')) return;
  final decoded = jsonDecode(line.substring(1)) as Map<String, Object?>;
  final method = decoded['method'];
  if (method == RemoteProtocol.initialize) {
    final hello = RemoteHello(
      protocol: RemoteProtocol.version,
      version: '1-test',
      platform: const RemotePlatform('linux', 'x64'),
      pid: process.pid,
      home: '/home/test',
      dataDir: '/home/test/.bc',
    );
    process.sendStdout(
      ':${jsonEncode({'jsonrpc': '2.0', 'id': decoded['id'], 'result': hello.toJson()})}\n',
    );
  } else if (method == RemoteProtocol.shutdown) {
    process.sendStdout(
      ':${jsonEncode({'jsonrpc': '2.0', 'id': decoded['id'], 'result': null})}\n',
    );
    process.drop(code: 0);
  }
}

/// Finds `/bin/sh` on POSIX hosts for live bootstrap script verification.
/// Skipped on Windows because Dart's overlapped named pipes are incompatible
/// with MSYS2/Cygwin's stdin pipe layer (`msys-2.0.dll`).
String? _findPosixSh() {
  if (Platform.isWindows) return null;
  return File('/bin/sh').existsSync() ? '/bin/sh' : null;
}

void main() {
  final sampleRaw = utf8.encode('#!/bin/sh\necho server-ok\n');
  final sampleGz = gzip.encode(sampleRaw);
  final sampleSha = '${crypto.sha256.convert(sampleGz)}';
  final sampleUrl = Uri.parse(
    'https://releases.example.com/baocode-server-linux-x64.gz',
  );

  test('bootstrapCommand produces a single-line POSIX script without quotes, '
      'backslashes, exclamation marks, or newlines', () {
    final launcher = SshLauncher(
      ssh: 'fake-ssh',
      binaries: _FakeBinaries('1-test', const {}),
    );
    final command = launcher.bootstrapCommand('sess1234', 'abc123');
    expect(command, startsWith("sh -c '"));
    expect(command, endsWith("'"));
    final inner = command.substring("sh -c '".length, command.length - 1);
    expect(inner, isNot(contains("'")));
    expect(inner, isNot(contains(r'\')));
    expect(inner, isNot(contains('!')));
    expect(inner, isNot(contains('\n')));
    expect(inner, isNot(contains('\r')));
    expect(inner, contains('BAOCODE-FALLBACK'));
    expect(inner, contains('sha256sum'));
    expect(inner, contains('shasum -a 256'));
    expect(inner, contains('--proto =https --proto-redir =https'));
    expect(inner, contains('--max-filesize 209715200'));
  });

  test('sends url mode and skips local binary read when remote direct download '
      'succeeds', () async {
    final binaries = _FakeDownloadableBinaries(
      '1-direct',
      {'linux-x64': sampleRaw},
      {
        'linux-x64': RemoteServerDownload(
          url: sampleUrl,
          size: sampleGz.length,
          sha256: sampleSha.toUpperCase(),
        ),
      },
    );
    final sentLines = <String>[];
    final progress = <String>[];
    final logs = <String>[];
    var sshStarts = 0;

    final launcher = SshLauncher(
      ssh: 'fake-ssh',
      binaries: binaries,
      useDynamicForward: false,
      log: logs.add,
      start: (_, args, {environment}) async {
        if (args.first == '-G') {
          return _oneShot(0, stdout: 'hostname dev\nport 22\n');
        }
        sshStarts++;
        final proc = _ScriptedProcess();
        var phase = 0;
        proc.onLine = (line) {
          if (phase == 0) {
            // Bootstrap script line sent to `sh -s`.
            phase = 1;
            proc.sendStdout(
              'BAOCODE-PROBE Linux x86_64\n'
              'BAOCODE-GZIP\n'
              'BAOCODE-HEADC\n'
              'BAOCODE-NEED\n',
            );
            return;
          }
          if (phase == 1) {
            sentLines.add(line);
            phase = 2;
            proc.sendStdout('BAOCODE-READY\nH0\n');
            return;
          }
          _handleRpcLine(proc, line);
        };
        return proc;
      },
    );

    final connection = await launcher.connect(
      SshTarget.parse('dev'),
      onProgress: progress.add,
    );
    addTearDown(connection.close);

    expect(sshStarts, 1);
    expect(sentLines, ['url $sampleUrl $sampleSha']);
    expect(binaries.reads, isEmpty);
    expect(binaries.gzippedReads, isEmpty);
    expect(progress, contains('Downloading the BaoCode server on dev'));
    expect(progress.any((line) => line.contains('Uploading')), isFalse);
    expect(logs.join('\n'), contains('server installed via direct download'));
    expect(logs.join('\n'), contains('install=direct_download'));
    expect(logs.join('\n'), contains('uploaded=false'));
  });

  for (final reason in ['download', 'no_tool', 'checksum']) {
    test('falls back to local gz upload in the same SSH connection on '
        'BAOCODE-FALLBACK $reason', () async {
      final binaries = _FakeDownloadableBinaries(
        '1-fallback-$reason',
        {'linux-x64': sampleRaw},
        {
          'linux-x64': RemoteServerDownload(
            url: sampleUrl,
            size: sampleGz.length,
            sha256: sampleSha,
          ),
        },
      );
      final controlLines = <String>[];
      final progress = <String>[];
      final logs = <String>[];
      var sshStarts = 0;
      late _ScriptedProcess activeProc;

      final launcher = SshLauncher(
        ssh: 'fake-ssh',
        binaries: binaries,
        useDynamicForward: false,
        log: logs.add,
        start: (_, args, {environment}) async {
          if (args.first == '-G') {
            return _oneShot(0, stdout: 'hostname dev\nport 22\n');
          }
          sshStarts++;
          final proc = activeProc = _ScriptedProcess();
          var phase = 0;
          proc.onLine = (line) {
            if (phase == 0) {
              phase = 1;
              proc.sendStdout(
                'BAOCODE-PROBE Linux x86_64\n'
                'BAOCODE-GZIP\n'
                'BAOCODE-HEADC\n'
                'BAOCODE-NEED\n',
              );
              return;
            }
            if (phase == 1) {
              // Local reads must not have happened before fallback.
              expect(binaries.reads, isEmpty);
              expect(binaries.gzippedReads, isEmpty);
              controlLines.add(line);
              phase = 2;
              proc.sendStdout('BAOCODE-FALLBACK $reason\n');
              return;
            }
            if (phase == 2) {
              controlLines.add(line);
              final parts = line.split(' ');
              expect(parts.first, 'gz');
              proc.expectRawBytes = int.parse(parts[1]);
              proc.onPayloadComplete = () {
                phase = 3;
                proc.sendStdout('BAOCODE-READY\nH0\n');
              };
              proc.sendStdout('BAOCODE-SEND\n');
              return;
            }
            _handleRpcLine(proc, line);
          };
          return proc;
        },
      );

      final connection = await launcher.connect(
        SshTarget.parse('dev'),
        onProgress: progress.add,
      );
      addTearDown(connection.close);

      expect(sshStarts, 1);
      expect(controlLines, [
        'url $sampleUrl $sampleSha',
        'gz ${sampleGz.length}',
      ]);
      expect(activeProc.receivedPayload, sampleGz);
      expect(binaries.gzippedReads, ['linux-x64']);
      expect(binaries.reads, isEmpty);
      expect(progress, contains('Downloading the BaoCode server on dev'));
      expect(progress, contains('Uploading the BaoCode server to dev'));
      expect(logs.join('\n'), contains('reason=$reason'));
      expect(logs.join('\n'), contains('install=upload'));
      expect(logs.join('\n'), contains('uploaded=true'));
    });
  }

  test('non-downloadable RemoteServerBinaries follows the original upload flow '
      'without sending url mode', () async {
    final binaries = _FakeBinaries('1-plain', {'linux-x64': sampleRaw});
    final controlLines = <String>[];
    final progress = <String>[];
    final logs = <String>[];
    var sshStarts = 0;

    final launcher = SshLauncher(
      ssh: 'fake-ssh',
      binaries: binaries,
      useDynamicForward: false,
      log: logs.add,
      start: (_, args, {environment}) async {
        if (args.first == '-G') {
          return _oneShot(0, stdout: 'hostname dev\nport 22\n');
        }
        sshStarts++;
        final proc = _ScriptedProcess();
        var phase = 0;
        proc.onLine = (line) {
          if (phase == 0) {
            phase = 1;
            proc.sendStdout(
              'BAOCODE-PROBE Linux x86_64\n'
              'BAOCODE-GZIP\n'
              'BAOCODE-HEADC\n'
              'BAOCODE-NEED\n',
            );
            return;
          }
          if (phase == 1) {
            controlLines.add(line);
            final parts = line.split(' ');
            expect(parts.first, 'gz');
            proc.expectRawBytes = int.parse(parts[1]);
            proc.onPayloadComplete = () {
              phase = 2;
              proc.sendStdout('BAOCODE-READY\nH0\n');
            };
            proc.sendStdout('BAOCODE-SEND\n');
            return;
          }
          _handleRpcLine(proc, line);
        };
        return proc;
      },
    );

    final connection = await launcher.connect(
      SshTarget.parse('dev'),
      onProgress: progress.add,
    );
    addTearDown(connection.close);

    expect(sshStarts, 1);
    expect(controlLines, hasLength(1));
    expect(controlLines.single, startsWith('gz '));
    expect(binaries.reads, ['linux-x64']);
    expect(progress, contains('Uploading the BaoCode server to dev'));
    expect(progress.any((line) => line.contains('Downloading')), isFalse);
    expect(logs.join('\n'), contains('install=upload'));
    expect(logs.join('\n'), contains('uploaded=true'));
  });

  test('skips url mode when downloadFor returns null or invalid metadata and '
      'falls back directly to local upload', () async {
    final binaries = _FakeDownloadableBinaries(
      '1-invalid-meta',
      {'linux-x64': sampleRaw},
      {
        'linux-x64': RemoteServerDownload(
          url: Uri.parse('file:///tmp/bad.gz'),
          size: sampleGz.length,
          sha256: 'not-a-sha256',
        ),
      },
    );
    final controlLines = <String>[];

    final launcher = SshLauncher(
      ssh: 'fake-ssh',
      binaries: binaries,
      useDynamicForward: false,
      start: (_, args, {environment}) async {
        if (args.first == '-G') {
          return _oneShot(0, stdout: 'hostname dev\nport 22\n');
        }
        final proc = _ScriptedProcess();
        var phase = 0;
        proc.onLine = (line) {
          if (phase == 0) {
            phase = 1;
            proc.sendStdout(
              'BAOCODE-PROBE Linux x86_64\n'
              'BAOCODE-GZIP\n'
              'BAOCODE-HEADC\n'
              'BAOCODE-NEED\n',
            );
            return;
          }
          if (phase == 1) {
            controlLines.add(line);
            final parts = line.split(' ');
            proc.expectRawBytes = int.parse(parts[1]);
            proc.onPayloadComplete = () {
              phase = 2;
              proc.sendStdout('BAOCODE-READY\nH0\n');
            };
            proc.sendStdout('BAOCODE-SEND\n');
            return;
          }
          _handleRpcLine(proc, line);
        };
        return proc;
      },
    );

    final connection = await launcher.connect(SshTarget.parse('dev'));
    addTearDown(connection.close);

    expect(controlLines, ['gz ${sampleGz.length}']);
    expect(binaries.gzippedReads, ['linux-x64']);
  });

  group('URL and probe guards', () {
    Future<List<String>> runWithDownload(
      RemoteServerDownload download, {
      bool allowLoopbackHttpDownload = false,
      bool hasGzip = true,
      List<String>? progressOut,
    }) async {
      final binaries = _FakeDownloadableBinaries(
        '1-url-guard',
        {'linux-x64': sampleRaw},
        {'linux-x64': download},
      );
      final controlLines = <String>[];
      final launcher = SshLauncher(
        ssh: 'fake-ssh',
        binaries: binaries,
        useDynamicForward: false,
        allowLoopbackHttpDownload: allowLoopbackHttpDownload,
        start: (_, args, {environment}) async {
          if (args.first == '-G') {
            return _oneShot(0, stdout: 'hostname dev\nport 22\n');
          }
          final proc = _ScriptedProcess();
          var phase = 0;
          proc.onLine = (line) {
            if (phase == 0) {
              phase = 1;
              proc.sendStdout(
                'BAOCODE-PROBE Linux x86_64\n'
                '${hasGzip ? 'BAOCODE-GZIP\n' : ''}'
                'BAOCODE-HEADC\n'
                'BAOCODE-NEED\n',
              );
              return;
            }
            if (phase == 1) {
              controlLines.add(line);
              if (line.startsWith('url ')) {
                phase = 2;
                proc.sendStdout('BAOCODE-READY\nH0\n');
                return;
              }
              final parts = line.split(' ');
              proc.expectRawBytes = int.parse(parts[1]);
              proc.onPayloadComplete = () {
                phase = 2;
                proc.sendStdout('BAOCODE-READY\nH0\n');
              };
              proc.sendStdout('BAOCODE-SEND\n');
              return;
            }
            _handleRpcLine(proc, line);
          };
          return proc;
        },
      );
      final connection = await launcher.connect(
        SshTarget.parse('dev'),
        onProgress: progressOut?.add,
      );
      await connection.close();
      return controlLines;
    }

    for (final entry in <String, RemoteServerDownload>{
      'non-loopback http': RemoteServerDownload(
        url: Uri.parse('http://releases.example.com/baocode-server.gz'),
        size: sampleGz.length,
        sha256: sampleSha,
      ),
      'loopback http by default': RemoteServerDownload(
        url: Uri.parse('http://127.0.0.1:8080/baocode-server.gz'),
        size: sampleGz.length,
        sha256: sampleSha,
      ),
      'https with userInfo': RemoteServerDownload(
        url: Uri.parse('https://user:pass@releases.example.com/server.gz'),
        size: sampleGz.length,
        sha256: sampleSha,
      ),
      'https with empty host': RemoteServerDownload(
        url: Uri.parse('https:///server.gz'),
        size: sampleGz.length,
        sha256: sampleSha,
      ),
      'zero size': RemoteServerDownload(
        url: sampleUrl,
        size: 0,
        sha256: sampleSha,
      ),
      'oversized archive (>200MB)': RemoteServerDownload(
        url: sampleUrl,
        size: 209715201,
        sha256: sampleSha,
      ),
    }.entries) {
      test('production default rejects ${entry.key}', () async {
        final progress = <String>[];
        final lines = await runWithDownload(entry.value, progressOut: progress);
        expect(lines, ['gz ${sampleGz.length}']);
        expect(progress.any((l) => l.contains('Downloading')), isFalse);
      });
    }

    for (final host in ['127.0.0.1', 'localhost', '[::1]']) {
      test('allowLoopbackHttpDownload permits http://$host', () async {
        final url = Uri.parse('http://$host:8080/server.gz');
        final lines = await runWithDownload(
          RemoteServerDownload(
            url: url,
            size: sampleGz.length,
            sha256: sampleSha,
          ),
          allowLoopbackHttpDownload: true,
        );
        expect(lines, ['url $url $sampleSha']);
      });
    }

    test('allowLoopbackHttpDownload still rejects non-loopback http and '
        'loopback http with userInfo', () async {
      final nonLoopback = await runWithDownload(
        RemoteServerDownload(
          url: Uri.parse('http://releases.example.com/server.gz'),
          size: sampleGz.length,
          sha256: sampleSha,
        ),
        allowLoopbackHttpDownload: true,
      );
      expect(nonLoopback, ['gz ${sampleGz.length}']);

      final withUserInfo = await runWithDownload(
        RemoteServerDownload(
          url: Uri.parse('http://user@127.0.0.1:8080/server.gz'),
          size: sampleGz.length,
          sha256: sampleSha,
        ),
        allowLoopbackHttpDownload: true,
      );
      expect(withUserInfo, ['gz ${sampleGz.length}']);
    });

    test(
      'hasGzip == false skips direct download and uploads raw binary without '
      'emitting Downloading progress',
      () async {
        final progress = <String>[];
        final lines = await runWithDownload(
          RemoteServerDownload(
            url: sampleUrl,
            size: sampleGz.length,
            sha256: sampleSha,
          ),
          hasGzip: false,
          progressOut: progress,
        );
        expect(lines, ['raw ${sampleRaw.length}']);
        expect(progress.any((l) => l.contains('Downloading')), isFalse);
        expect(progress, contains('Uploading the BaoCode server to dev'));
      },
    );
  });

  group('live POSIX sh execution of bootstrap script', () {
    final posixSh = _findPosixSh();
    if (posixSh == null) return;

    late Directory sandbox;
    late Directory home;
    late Directory binDir;
    late HttpServer httpServer;
    late List<int>? servedBytes;
    late int servedStatus;
    late List<String> httpRequests;

    setUp(() async {
      sandbox = Directory.systemTemp.createTempSync('baocode-sh-dl-');
      home = Directory('${sandbox.path}${Platform.pathSeparator}home')
        ..createSync();
      binDir = Directory('${sandbox.path}${Platform.pathSeparator}bin')
        ..createSync();
      // Fake uname so the script always probes as Linux x86_64 even on
      // Windows MSYS2 (where uname -s reports MSYS_NT-*).
      final uname = File('${binDir.path}${Platform.pathSeparator}uname');
      uname.writeAsStringSync(
        '#!/bin/sh\n'
        'case "\$1" in\n'
        '  -s) echo Linux ;;\n'
        '  -m) echo x86_64 ;;\n'
        'esac\n',
      );
      if (!Platform.isWindows) {
        Process.runSync('chmod', ['+x', uname.path]);
      }
      servedBytes = null;
      servedStatus = HttpStatus.ok;
      httpRequests = [];
      httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      httpServer.listen((request) async {
        httpRequests.add(request.uri.path);
        request.response.statusCode = servedStatus;
        if (servedBytes != null) request.response.add(servedBytes!);
        await request.response.close();
      });
    });

    tearDown(() async {
      await httpServer.close(force: true);
      if (sandbox.existsSync()) {
        sandbox.deleteSync(recursive: true);
      }
    });

    /// Extracts the inner bootstrap script from [launcher.bootstrapCommand]
    /// and runs it inside real POSIX `sh -s` in [home].
    Future<Process> startBootstrapSh(
      SshLauncher launcher, {
      required String extraPathPrefix,
      bool omitSystemPath = false,
    }) async {
      final pathEnv = omitSystemPath
          ? extraPathPrefix
          : '$extraPathPrefix:/usr/bin:/bin';
      final cmd = launcher.bootstrapCommand('sess01', 'nonce01');
      final inner = cmd.substring("sh -c '".length, cmd.length - 1);
      final proc = await Process.start(
        posixSh,
        const ['-s'],
        workingDirectory: home.path,
        environment: {'HOME': home.path, 'PATH': pathEnv},
        includeParentEnvironment: false,
      );
      proc.stdin.add(utf8.encode('$inner\n'));
      await proc.stdin.flush();
      return proc;
    }

    /// A minimal self-contained POSIX server script that prints a marker and
    /// exits 0 so the real `exec $session` step can be verified cleanly.
    final dummyServer = utf8.encode('#!/bin/sh\necho DUMMY-SERVER-RAN\n');
    final dummyServerGz = gzip.encode(dummyServer);
    final dummyServerSha = '${crypto.sha256.convert(dummyServerGz)}';

    test('real sh: bootstrap script passes sh -n syntax check', () async {
      final launcher = SshLauncher(
        ssh: 'fake-ssh',
        binaries: _FakeBinaries('1-sh-syntax', const {}),
      );
      final cmd = launcher.bootstrapCommand('sess01', 'nonce01');
      final inner = cmd.substring("sh -c '".length, cmd.length - 1);
      final result = await Process.run(posixSh, ['-n', '-c', inner]);
      expect(result.exitCode, 0, reason: 'sh -n stderr: ${result.stderr}');
    });

    test('real sh: curl direct download + SHA-256 verification succeeds', () async {
      servedBytes = dummyServerGz;
      final launcher = SshLauncher(
        ssh: 'fake-ssh',
        binaries: _FakeBinaries('1-sh-ok', const {}),
      );
      final proc = await startBootstrapSh(
        launcher,
        extraPathPrefix: binDir.path,
      );
      final lines = <String>[];
      final stderrBuf = StringBuffer();
      final stderrSub = proc.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(stderrBuf.write);
      final sawNeed = Completer<void>();
      final sub = proc.stdout
          .transform(const Utf8Decoder())
          .transform(const LineSplitter())
          .listen((line) {
            lines.add(line);
            if (line == 'BAOCODE-NEED' && !sawNeed.isCompleted) {
              sawNeed.complete();
            }
          });
      await sawNeed.future.timeout(const Duration(seconds: 10));

      final url = 'http://127.0.0.1:${httpServer.port}/server.gz';
      proc.stdin.add(utf8.encode('url $url $dummyServerSha\n'));
      await proc.stdin.flush();

      final code = await proc.exitCode.timeout(const Duration(seconds: 15));
      await sub.cancel();
      await stderrSub.cancel();

      expect(code, 0, reason: 'stdout=$lines stderr=$stderrBuf');
      expect(httpRequests, [
        '/server.gz',
      ], reason: 'stdout=$lines stderr=$stderrBuf');
      expect(lines, contains('BAOCODE-READY'));
      expect(lines, contains('DUMMY-SERVER-RAN'));
      expect(lines.any((l) => l.startsWith('BAOCODE-FALLBACK')), isFalse);

      final installed = File(
        '${home.path}${Platform.pathSeparator}.baocode-server'
        '${Platform.pathSeparator}1-sh-ok${Platform.pathSeparator}baocode-server',
      );
      expect(installed.existsSync(), isTrue);
      expect(installed.readAsBytesSync(), dummyServer);
      final tempFiles = installed.parent
          .listSync()
          .where((e) => e.uri.pathSegments.last.startsWith('.'))
          .toList();
      expect(tempFiles, isEmpty);
    });

    test('real sh: SHA-256 mismatch rejects download, cleans temp files, emits '
        'BAOCODE-FALLBACK checksum, and installs from same-connection stdin', () async {
      servedBytes = gzip.encode(utf8.encode('#!/bin/sh\necho EVIL\n'));
      final launcher = SshLauncher(
        ssh: 'fake-ssh',
        binaries: _FakeBinaries('1-sh-badsha', const {}),
      );
      final proc = await startBootstrapSh(
        launcher,
        extraPathPrefix: binDir.path,
      );
      final lines = <String>[];
      final stderrBuf = StringBuffer();
      final stderrSub = proc.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(stderrBuf.write);
      final sawNeed = Completer<void>();
      final sawFallback = Completer<void>();
      final sawSend = Completer<void>();
      final sub = proc.stdout
          .transform(const Utf8Decoder())
          .transform(const LineSplitter())
          .listen((line) {
            lines.add(line);
            if (line == 'BAOCODE-NEED' && !sawNeed.isCompleted) {
              sawNeed.complete();
            } else if (line.startsWith('BAOCODE-FALLBACK') &&
                !sawFallback.isCompleted) {
              sawFallback.complete();
            } else if (line == 'BAOCODE-SEND' && !sawSend.isCompleted) {
              sawSend.complete();
            }
          });

      await sawNeed.future.timeout(const Duration(seconds: 10));
      final url = 'http://127.0.0.1:${httpServer.port}/tampered.gz';
      proc.stdin.add(utf8.encode('url $url $dummyServerSha\n'));
      await proc.stdin.flush();

      await sawFallback.future.timeout(const Duration(seconds: 15));
      expect(
        lines,
        contains('BAOCODE-FALLBACK checksum'),
        reason: 'stdout=$lines stderr=$stderrBuf',
      );

      // Temp archive must already be cleaned and server must NOT be installed.
      final versionDir = Directory(
        '${home.path}${Platform.pathSeparator}.baocode-server'
        '${Platform.pathSeparator}1-sh-badsha',
      );
      if (versionDir.existsSync()) {
        expect(versionDir.listSync(), isEmpty);
      }

      // Now upload the verified binary on the exact same sh process!
      proc.stdin.add(utf8.encode('gz ${dummyServerGz.length}\n'));
      await proc.stdin.flush();
      await sawSend.future.timeout(const Duration(seconds: 10));
      proc.stdin.add(dummyServerGz);
      await proc.stdin.flush();

      final code = await proc.exitCode.timeout(const Duration(seconds: 15));
      await sub.cancel();
      await stderrSub.cancel();

      expect(code, 0, reason: 'stdout=$lines stderr=$stderrBuf');
      expect(lines, contains('BAOCODE-READY'));
      expect(lines, contains('DUMMY-SERVER-RAN'));
      expect(
        File('${versionDir.path}${Platform.pathSeparator}baocode-server')
            .readAsBytesSync(),
        dummyServer,
      );
    });

    test(
      'real sh: HTTP 500 download failure cleans temp files, emits '
      'BAOCODE-FALLBACK download, and falls back in same connection',
      () async {
        servedStatus = HttpStatus.internalServerError;
        servedBytes = utf8.encode('boom');
        final launcher = SshLauncher(
          ssh: 'fake-ssh',
          binaries: _FakeBinaries('1-sh-http500', const {}),
        );
        final proc = await startBootstrapSh(
          launcher,
          extraPathPrefix: binDir.path,
        );
        final lines = <String>[];
        final stderrBuf = StringBuffer();
        final stderrSub = proc.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .listen(stderrBuf.write);
        final sawNeed = Completer<void>();
        final sawFallback = Completer<void>();
        final sawSend = Completer<void>();
        final sub = proc.stdout
            .transform(const Utf8Decoder())
            .transform(const LineSplitter())
            .listen((line) {
              lines.add(line);
              if (line == 'BAOCODE-NEED' && !sawNeed.isCompleted) {
                sawNeed.complete();
              } else if (line.startsWith('BAOCODE-FALLBACK') &&
                  !sawFallback.isCompleted) {
                sawFallback.complete();
              } else if (line == 'BAOCODE-SEND' && !sawSend.isCompleted) {
                sawSend.complete();
              }
            });

        await sawNeed.future.timeout(const Duration(seconds: 10));
        final url = 'http://127.0.0.1:${httpServer.port}/fail.gz';
        proc.stdin.add(utf8.encode('url $url $dummyServerSha\n'));
        await proc.stdin.flush();

        await sawFallback.future.timeout(const Duration(seconds: 15));
        expect(
          lines,
          contains('BAOCODE-FALLBACK download'),
          reason: 'stdout=$lines stderr=$stderrBuf',
        );

        proc.stdin.add(utf8.encode('gz ${dummyServerGz.length}\n'));
        await proc.stdin.flush();
        await sawSend.future.timeout(const Duration(seconds: 10));
        proc.stdin.add(dummyServerGz);
        await proc.stdin.flush();

        final code = await proc.exitCode.timeout(const Duration(seconds: 15));
        await sub.cancel();
        await stderrSub.cancel();

        expect(code, 0, reason: 'stdout=$lines stderr=$stderrBuf');
        expect(lines, contains('BAOCODE-READY'));
        expect(lines, contains('DUMMY-SERVER-RAN'));
      },
    );

    test('real sh: missing curl and wget emits BAOCODE-FALLBACK no_tool and '
        'falls back in same connection', () async {
      final restrictedBin = Directory('${sandbox.path}/restricted')
        ..createSync();
      File('${restrictedBin.path}/uname').writeAsStringSync(
        '#!/bin/sh\n'
        'case "\$1" in\n'
        '  -s) echo Linux ;;\n'
        '  -m) echo x86_64 ;;\n'
        'esac\n',
      );
      Process.runSync('chmod', ['+x', '${restrictedBin.path}/uname']);
      for (final tool in [
        'gzip',
        'head',
        'mkdir',
        'chmod',
        'mv',
        'rm',
        'sha256sum',
        'shasum',
      ]) {
        File? target;
        for (final dir in ['/usr/bin', '/bin']) {
          final candidate = File('$dir/$tool');
          if (candidate.existsSync()) {
            target = candidate;
            break;
          }
        }
        if (target == null) continue;
        final wrapper = File('${restrictedBin.path}/$tool');
        wrapper.writeAsStringSync('#!/bin/sh\nexec "${target.path}" "\$@"\n');
        Process.runSync('chmod', ['+x', wrapper.path]);
      }

      final launcher = SshLauncher(
        ssh: 'fake-ssh',
        binaries: _FakeBinaries('1-sh-notool', const {}),
      );
      final proc = await startBootstrapSh(
        launcher,
        extraPathPrefix: restrictedBin.path,
        omitSystemPath: true,
      );
      final lines = <String>[];
      final stderrBuf = StringBuffer();
      final stderrSub = proc.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(stderrBuf.write);
      final sawNeed = Completer<void>();
      final sawFallback = Completer<void>();
      final sawSend = Completer<void>();
      final sub = proc.stdout
          .transform(const Utf8Decoder())
          .transform(const LineSplitter())
          .listen((line) {
            lines.add(line);
            if (line == 'BAOCODE-NEED' && !sawNeed.isCompleted) {
              sawNeed.complete();
            } else if (line.startsWith('BAOCODE-FALLBACK') &&
                !sawFallback.isCompleted) {
              sawFallback.complete();
            } else if (line == 'BAOCODE-SEND' && !sawSend.isCompleted) {
              sawSend.complete();
            }
          });

      await sawNeed.future.timeout(const Duration(seconds: 10));
      proc.stdin.add(
        utf8.encode(
          'url http://127.0.0.1:${httpServer.port}/x.gz $dummyServerSha\n',
        ),
      );
      await proc.stdin.flush();

      await sawFallback.future.timeout(const Duration(seconds: 15));
      expect(
        lines,
        contains('BAOCODE-FALLBACK no_tool'),
        reason: 'stdout=$lines stderr=$stderrBuf',
      );
      expect(httpRequests, isEmpty);

      proc.stdin.add(utf8.encode('gz ${dummyServerGz.length}\n'));
      await proc.stdin.flush();
      await sawSend.future.timeout(const Duration(seconds: 10));
      proc.stdin.add(dummyServerGz);
      await proc.stdin.flush();

      final code = await proc.exitCode.timeout(const Duration(seconds: 15));
      await sub.cancel();
      await stderrSub.cancel();

      expect(code, 0, reason: 'stdout=$lines stderr=$stderrBuf');
      expect(lines, contains('BAOCODE-READY'));
      expect(lines, contains('DUMMY-SERVER-RAN'));
    });

    Directory buildRestrictedBin(String name, List<String> tools) {
      final dir = Directory('${sandbox.path}/$name')..createSync();
      File('${dir.path}/uname').writeAsStringSync(
        '#!/bin/sh\n'
        'case "\$1" in\n'
        '  -s) echo Linux ;;\n'
        '  -m) echo x86_64 ;;\n'
        'esac\n',
      );
      Process.runSync('chmod', ['+x', '${dir.path}/uname']);
      for (final tool in tools) {
        File? target;
        for (final search in ['/usr/bin', '/bin']) {
          final candidate = File('$search/$tool');
          if (candidate.existsSync()) {
            target = candidate;
            break;
          }
        }
        if (target == null) continue;
        final wrapper = File('${dir.path}/$tool');
        wrapper.writeAsStringSync('#!/bin/sh\nexec "${target.path}" "\$@"\n');
        Process.runSync('chmod', ['+x', wrapper.path]);
      }
      return dir;
    }

    String? findSystemTool(String tool) {
      for (final dir in ['/usr/bin', '/bin']) {
        final candidate = File('$dir/$tool');
        if (candidate.existsSync()) return candidate.path;
      }
      return null;
    }

    for (final mode in ['gnu', 'busybox']) {
      test('real sh: restricted PATH with only $mode wget (no curl) downloads '
          'and verifies server', () async {
        servedBytes = dummyServerGz;
        final curlPath = findSystemTool('curl');
        expect(curlPath, isNotNull, reason: 'test shim requires system curl');
        final restrictedBin = buildRestrictedBin('wget-$mode', [
          'gzip',
          'head',
          'mkdir',
          'chmod',
          'mv',
          'rm',
          'sleep',
          'sha256sum',
          'shasum',
        ]);
        final argsLog = File('${sandbox.path}/wget-$mode.args');
        final wgetScript = mode == 'gnu'
            ? '#!/bin/sh\n'
                  'if [ "\$1" = "--version" ]; then echo "GNU Wget 1.21"; exit 0; fi\n'
                  'printf "%s\\n" "\$@" > "${argsLog.path}"\n'
                  'out=\n'
                  'url=\n'
                  'while [ "\$#" -gt 0 ]; do\n'
                  '  case "\$1" in\n'
                  '    -O) out="\$2"; shift 2 ;;\n'
                  '    -T|-t) shift 2 ;;\n'
                  '    -q) shift ;;\n'
                  '    --) shift; url="\$1"; break ;;\n'
                  '    *) url="\$1"; shift ;;\n'
                  '  esac\n'
                  'done\n'
                  'exec "$curlPath" -fsSL -o "\$out" -- "\$url"\n'
            : '#!/bin/sh\n'
                  'if [ "\$1" = "--version" ]; then exit 1; fi\n'
                  'printf "%s\\n" "\$@" > "${argsLog.path}"\n'
                  'out=\n'
                  'url=\n'
                  'while [ "\$#" -gt 0 ]; do\n'
                  '  case "\$1" in\n'
                  '    -O) out="\$2"; shift 2 ;;\n'
                  '    -T) shift 2 ;;\n'
                  '    -q) shift ;;\n'
                  '    --) exit 99 ;;\n'
                  '    *) url="\$1"; shift ;;\n'
                  '  esac\n'
                  'done\n'
                  'exec "$curlPath" -fsSL -o "\$out" -- "\$url"\n';
        final wgetFile = File('${restrictedBin.path}/wget')
          ..writeAsStringSync(wgetScript);
        Process.runSync('chmod', ['+x', wgetFile.path]);

        final launcher = SshLauncher(
          ssh: 'fake-ssh',
          binaries: _FakeBinaries('1-sh-wget-$mode', const {}),
        );
        final proc = await startBootstrapSh(
          launcher,
          extraPathPrefix: restrictedBin.path,
          omitSystemPath: true,
        );
        final lines = <String>[];
        final stderrBuf = StringBuffer();
        final stderrSub = proc.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .listen(stderrBuf.write);
        final sawNeed = Completer<void>();
        final sub = proc.stdout
            .transform(const Utf8Decoder())
            .transform(const LineSplitter())
            .listen((line) {
              lines.add(line);
              if (line == 'BAOCODE-NEED' && !sawNeed.isCompleted) {
                sawNeed.complete();
              }
            });

        await sawNeed.future.timeout(const Duration(seconds: 10));
        final url = 'http://127.0.0.1:${httpServer.port}/wget-$mode.gz';
        proc.stdin.add(utf8.encode('url $url $dummyServerSha\n'));
        await proc.stdin.flush();

        final code = await proc.exitCode.timeout(const Duration(seconds: 15));
        await sub.cancel();
        await stderrSub.cancel();

        expect(code, 0, reason: 'stdout=$lines stderr=$stderrBuf');
        expect(httpRequests, ['/wget-$mode.gz']);
        expect(lines, contains('BAOCODE-READY'));
        expect(lines, contains('DUMMY-SERVER-RAN'));
        expect(lines.any((l) => l.startsWith('BAOCODE-FALLBACK')), isFalse);
        final recordedArgs = argsLog.readAsLinesSync();
        if (mode == 'gnu') {
          expect(recordedArgs, contains('--'));
        } else {
          expect(recordedArgs, isNot(contains('--')));
        }
        final versionDir = Directory(
          '${home.path}/.baocode-server/1-sh-wget-$mode',
        );
        final leftovers = versionDir
            .listSync()
            .where((e) => e.uri.pathSegments.last.startsWith('.'))
            .toList();
        expect(leftovers, isEmpty);
      });
    }

    test('real sh: restricted PATH with only shasum (no sha256sum) verifies '
        'SHA-256 and installs server', () async {
      servedBytes = dummyServerGz;
      final restrictedBin = buildRestrictedBin('shasum-only', [
        'curl',
        'gzip',
        'head',
        'mkdir',
        'chmod',
        'mv',
        'rm',
        'shasum',
      ]);
      if (!File('${restrictedBin.path}/shasum').existsSync()) {
        final sha256sum = findSystemTool('sha256sum');
        expect(sha256sum, isNotNull, reason: 'need shasum or sha256sum');
        final shim = File('${restrictedBin.path}/shasum')
          ..writeAsStringSync(
            '#!/bin/sh\n'
            'if [ "\$1" != "-a" ] || [ "\$2" != "256" ]; then exit 2; fi\n'
            'shift 2\n'
            'exec "$sha256sum" "\$@"\n',
          );
        Process.runSync('chmod', ['+x', shim.path]);
      }
      expect(File('${restrictedBin.path}/sha256sum').existsSync(), isFalse);

      final launcher = SshLauncher(
        ssh: 'fake-ssh',
        binaries: _FakeBinaries('1-sh-shasum', const {}),
      );
      final proc = await startBootstrapSh(
        launcher,
        extraPathPrefix: restrictedBin.path,
        omitSystemPath: true,
      );
      final lines = <String>[];
      final stderrBuf = StringBuffer();
      final stderrSub = proc.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(stderrBuf.write);
      final sawNeed = Completer<void>();
      final sub = proc.stdout
          .transform(const Utf8Decoder())
          .transform(const LineSplitter())
          .listen((line) {
            lines.add(line);
            if (line == 'BAOCODE-NEED' && !sawNeed.isCompleted) {
              sawNeed.complete();
            }
          });

      await sawNeed.future.timeout(const Duration(seconds: 10));
      final url = 'http://127.0.0.1:${httpServer.port}/shasum.gz';
      proc.stdin.add(utf8.encode('url $url $dummyServerSha\n'));
      await proc.stdin.flush();

      final code = await proc.exitCode.timeout(const Duration(seconds: 15));
      await sub.cancel();
      await stderrSub.cancel();

      expect(code, 0, reason: 'stdout=$lines stderr=$stderrBuf');
      expect(httpRequests, ['/shasum.gz']);
      expect(lines, contains('BAOCODE-READY'));
      expect(lines, contains('DUMMY-SERVER-RAN'));
      expect(lines.any((l) => l.startsWith('BAOCODE-FALLBACK')), isFalse);
    });

    test('real sh: slow wget without timeout command is killed by watchdog, '
        'cleans .download-* files, and falls back to same-connection upload', () async {
      final restrictedBin = buildRestrictedBin('wget-watchdog', [
        'gzip',
        'head',
        'mkdir',
        'chmod',
        'mv',
        'rm',
        'sleep',
        'sha256sum',
        'shasum',
      ]);
      expect(File('${restrictedBin.path}/timeout').existsSync(), isFalse);
      expect(File('${restrictedBin.path}/curl').existsSync(), isFalse);
      final sleepPath = findSystemTool('sleep')!;
      final wgetFile = File('${restrictedBin.path}/wget')
        ..writeAsStringSync(
          '#!/bin/sh\n'
          'if [ "\$1" = "--version" ]; then echo "GNU Wget 1.21"; exit 0; fi\n'
          'out=\n'
          'while [ "\$#" -gt 0 ]; do\n'
          '  case "\$1" in\n'
          '    -O) out="\$2"; shift 2 ;;\n'
          '    -T|-t) shift 2 ;;\n'
          '    -q) shift ;;\n'
          '    --) break ;;\n'
          '    *) shift ;;\n'
          '  esac\n'
          'done\n'
          'echo partial-drip > "\$out"\n'
          'exec "$sleepPath" 60\n',
        );
      Process.runSync('chmod', ['+x', wgetFile.path]);

      final launcher = SshLauncher(
        ssh: 'fake-ssh',
        binaries: _FakeBinaries('1-sh-watchdog', const {}),
      );
      final proc = await startBootstrapSh(
        launcher,
        extraPathPrefix: restrictedBin.path,
        omitSystemPath: true,
      );
      final lines = <String>[];
      final stderrBuf = StringBuffer();
      final stderrSub = proc.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(stderrBuf.write);
      final sawNeed = Completer<void>();
      final sawFallback = Completer<void>();
      final sawSend = Completer<void>();
      final sub = proc.stdout
          .transform(const Utf8Decoder())
          .transform(const LineSplitter())
          .listen((line) {
            lines.add(line);
            if (line == 'BAOCODE-NEED' && !sawNeed.isCompleted) {
              sawNeed.complete();
            } else if (line.startsWith('BAOCODE-FALLBACK') &&
                !sawFallback.isCompleted) {
              sawFallback.complete();
            } else if (line == 'BAOCODE-SEND' && !sawSend.isCompleted) {
              sawSend.complete();
            }
          });

      await sawNeed.future.timeout(const Duration(seconds: 10));
      final url = 'http://127.0.0.1:${httpServer.port}/slow.gz';
      proc.stdin.add(utf8.encode('url $url $dummyServerSha\n'));
      await proc.stdin.flush();

      // Must time out via the 30s POSIX watchdog before Dart's 45s cap.
      await sawFallback.future.timeout(const Duration(seconds: 40));
      expect(
        lines,
        contains('BAOCODE-FALLBACK download'),
        reason: 'stdout=$lines stderr=$stderrBuf',
      );

      final versionDir = Directory(
        '${home.path}/.baocode-server/1-sh-watchdog',
      );
      if (versionDir.existsSync()) {
        final leftovers = versionDir
            .listSync()
            .where((e) => e.uri.pathSegments.last.startsWith('.download-'))
            .toList();
        expect(leftovers, isEmpty);
      }

      proc.stdin.add(utf8.encode('gz ${dummyServerGz.length}\n'));
      await proc.stdin.flush();
      await sawSend.future.timeout(const Duration(seconds: 10));
      proc.stdin.add(dummyServerGz);
      await proc.stdin.flush();

      final code = await proc.exitCode.timeout(const Duration(seconds: 15));
      await sub.cancel();
      await stderrSub.cancel();

      expect(code, 0, reason: 'stdout=$lines stderr=$stderrBuf');
      expect(lines, contains('BAOCODE-READY'));
      expect(lines, contains('DUMMY-SERVER-RAN'));
      final leftoversAfter = versionDir
          .listSync()
          .where((e) => e.uri.pathSegments.last.startsWith('.'))
          .toList();
      expect(leftoversAfter, isEmpty);
    }, timeout: const Timeout(Duration(seconds: 60)));
  });
}
