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
  });
}
