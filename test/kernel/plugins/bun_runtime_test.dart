import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/kernel/plugins/bun_runtime.dart';
import 'package:baocode/kernel/plugins/bun_runtime_io.dart';
import 'package:bao_remote/lsp_install.dart' show CommandResult, CommandRunner;
import 'package:bao_remote/protocol.dart' show RemotePlatform;
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeRunner implements CommandRunner {
  _FakeRunner(this.onRun);

  final Future<CommandResult> Function(String exe, List<String> args) onRun;
  final List<(String, List<String>)> calls = [];

  @override
  Future<CommandResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) {
    calls.add((executable, List.of(arguments)));
    return onRun(executable, arguments);
  }
}

/// Builds a valid uncompressed (store) ZIP archive with the given entries.
Uint8List _buildZip(Map<String, List<int>> files) {
  final local = BytesBuilder(copy: false);
  final central = BytesBuilder(copy: false);
  var count = 0;

  for (final MapEntry(key: name, value: content) in files.entries) {
    final nameBytes = utf8.encode(name);
    final data = Uint8List.fromList(content);
    final crc = _crc32(data);
    final localOffset = local.length;

    final lfh = ByteData(30);
    lfh.setUint32(0, 0x04034b50, Endian.little);
    lfh.setUint16(4, 20, Endian.little);
    lfh.setUint16(6, 0x0800, Endian.little); // UTF-8
    lfh.setUint16(8, 0, Endian.little); // stored
    lfh.setUint32(14, crc, Endian.little);
    lfh.setUint32(18, data.length, Endian.little);
    lfh.setUint32(22, data.length, Endian.little);
    lfh.setUint16(26, nameBytes.length, Endian.little);
    local
      ..add(lfh.buffer.asUint8List())
      ..add(nameBytes)
      ..add(data);

    final cdh = ByteData(46);
    cdh.setUint32(0, 0x02014b50, Endian.little);
    cdh.setUint16(4, (3 << 8) | 20, Endian.little); // Unix
    cdh.setUint16(6, 20, Endian.little);
    cdh.setUint16(8, 0x0800, Endian.little);
    cdh.setUint16(10, 0, Endian.little);
    cdh.setUint32(16, crc, Endian.little);
    cdh.setUint32(20, data.length, Endian.little);
    cdh.setUint32(24, data.length, Endian.little);
    cdh.setUint16(28, nameBytes.length, Endian.little);
    cdh.setUint32(38, 0x01ed << 16, Endian.little); // 0755
    cdh.setUint32(42, localOffset, Endian.little);
    central
      ..add(cdh.buffer.asUint8List())
      ..add(nameBytes);
    count++;
  }

  final cdOffset = local.length;
  final cdBytes = central.takeBytes();
  final eocd = ByteData(22);
  eocd.setUint32(0, 0x06054b50, Endian.little);
  eocd.setUint16(8, count, Endian.little);
  eocd.setUint16(10, count, Endian.little);
  eocd.setUint32(12, cdBytes.length, Endian.little);
  eocd.setUint32(16, cdOffset, Endian.little);

  return Uint8List.fromList([
    ...local.takeBytes(),
    ...cdBytes,
    ...eocd.buffer.asUint8List(),
  ]);
}

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : crc >>> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}

void main() {
  final previousOverrides = HttpOverrides.current;
  setUpAll(() => HttpOverrides.global = null);
  tearDownAll(() => HttpOverrides.global = previousOverrides);

  group('BunRuntime', () {
    test('maps OS/arch/libc/avx2 to release zip asset names', () {
      expect(
        BunRuntime.assetNameFor(os: 'darwin', arch: 'arm64'),
        'bun-darwin-aarch64.zip',
      );
      expect(
        BunRuntime.assetNameFor(os: 'darwin', arch: 'x64'),
        'bun-darwin-x64.zip',
      );
      expect(
        BunRuntime.assetNameFor(os: 'linux', arch: 'x64'),
        'bun-linux-x64.zip',
      );
      expect(
        BunRuntime.assetNameFor(os: 'linux', arch: 'x64', libc: 'musl'),
        'bun-linux-x64-musl.zip',
      );
      expect(
        BunRuntime.assetNameFor(os: 'linux', arch: 'x64', hasAvx2: false),
        'bun-linux-x64-baseline.zip',
      );
      expect(
        BunRuntime.assetNameFor(os: 'linux', arch: 'arm64'),
        'bun-linux-aarch64.zip',
      );
      expect(
        BunRuntime.assetNameFor(os: 'win', arch: 'x64'),
        'bun-windows-x64.zip',
      );
      expect(
        BunRuntime.assetNameFor(os: 'win', arch: 'arm64'),
        'bun-windows-aarch64.zip',
      );
      expect(BunRuntime.assetNameFor(os: 'linux', arch: 'riscv64'), isNull);
    });

    test('parses SHASUMS256.txt lines', () {
      final hash = 'a' * 64;
      final hash2 = 'B' * 64;
      final parsed = BunRuntime.parseShaSums('''
# comment
$hash  bun-darwin-aarch64.zip
$hash2 *bun-linux-x64.zip
not-a-hash line
''');
      expect(parsed, {
        'bun-darwin-aarch64.zip': hash,
        'bun-linux-x64.zip': 'b' * 64,
      });
    });

    test(
      'downloads, verifies SHA-256, unpacks nested binary, and detects it',
      () async {
        final temp = Directory.systemTemp.createTempSync('bun-rt-test-');
        addTearDown(() => temp.deleteSync(recursive: true));

        final zipBytes = _buildZip({
          'bun-darwin-aarch64/bun': utf8.encode('#!/bin/sh\necho 1.4.2\n'),
        });
        final sha = '${crypto.sha256.convert(zipBytes)}';
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        server.listen((req) {
          if (req.uri.path == '/bun-v1.4.2/SHASUMS256.txt') {
            req.response
              ..headers.contentType = ContentType.text
              ..write('$sha  bun-darwin-aarch64.zip\n')
              ..close();
          } else if (req.uri.path == '/bun-v1.4.2/bun-darwin-aarch64.zip') {
            req.response
              ..contentLength = zipBytes.length
              ..add(zipBytes)
              ..close();
          } else {
            req.response
              ..statusCode = HttpStatus.notFound
              ..close();
          }
        });

        final runner = _FakeRunner((exe, args) async {
          if (exe == 'chmod') return const CommandResult(0);
          if (args.contains('--version')) {
            return const CommandResult(0, stdout: '1.4.2\n');
          }
          return const CommandResult(1);
        });

        final runtime = IoBunRuntime(
          root: p.join(temp.path, 'bun'),
          version: '1.4.2',
          releaseBaseUrl: 'http://127.0.0.1:${server.port}',
          client: HttpClient.new,
          runner: runner,
          environment: () async => const {'PATH': ''},
          platform: () => const RemotePlatform('darwin', 'arm64'),
          includeSystemFallbacks: false,
        );
        addTearDown(runtime.dispose);

        expect(await runtime.detect(), isNull);
        final progress = <double>[];
        final install = await runtime.download(onProgress: progress.add);
        expect(install.source, BunSource.managed);
        expect(install.version, '1.4.2');
        expect(File(install.executable).existsSync(), isTrue);
        expect(progress.last, 1.0);
        expect(runtime.downloading, isFalse);
        expect(runtime.error, isNull);
        expect(
          runner.calls.any((c) => c.$1 == 'chmod' && c.$2.contains('+x')),
          isTrue,
        );

        // Re-detecting finds the managed install without downloading.
        final detected = await runtime.detect();
        expect(detected, install);

        // Configured path takes precedence over managed install.
        final customBun = File(p.join(temp.path, 'custom-bun'))
          ..writeAsStringSync('fake');
        runtime.configuredPath = customBun.path;
        final configured = await runtime.detect();
        expect(configured?.source, BunSource.configured);
        expect(configured?.executable, customBun.path);
      },
    );

    test('rejects SHA-256 mismatch without writing installed.json', () async {
      final temp = Directory.systemTemp.createTempSync('bun-rt-bad-');
      addTearDown(() => temp.deleteSync(recursive: true));

      final zipBytes = _buildZip({
        'bun-darwin-aarch64/bun': [1, 2, 3],
      });
      final wrongSha = '0' * 64;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) {
        if (req.uri.path.endsWith('SHASUMS256.txt')) {
          req.response
            ..write('$wrongSha  bun-darwin-aarch64.zip\n')
            ..close();
        } else {
          req.response
            ..add(zipBytes)
            ..close();
        }
      });

      final root = p.join(temp.path, 'bun');
      final runtime = IoBunRuntime(
        root: root,
        version: '1.4.2',
        releaseBaseUrl: 'http://127.0.0.1:${server.port}',
        client: HttpClient.new,
        runner: _FakeRunner((_, _) async => const CommandResult(0)),
        environment: () async => const {},
        platform: () => const RemotePlatform('darwin', 'arm64'),
        includeSystemFallbacks: false,
      );
      addTearDown(runtime.dispose);

      await expectLater(
        runtime.download(),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'msg',
            allOf(
              contains('SHA-256'),
              contains('checksum mismatch'),
              isNot(matches(RegExp('bun', caseSensitive: false))),
            ),
          ),
        ),
      );
      expect(runtime.downloading, isFalse);
      expect(runtime.error, contains('checksum mismatch'));
      expect(
        runtime.error,
        isNot(matches(RegExp('bun', caseSensitive: false))),
      );
      expect(File(p.join(root, 'installed.json')).existsSync(), isFalse);
    });

    test('ignores managed installed.json with escaping version', () async {
      final temp = Directory.systemTemp.createTempSync('bun-rt-esc-');
      addTearDown(() => temp.deleteSync(recursive: true));

      final root = p.join(temp.path, 'tools', 'bun');
      Directory(root).createSync(recursive: true);
      final outsideBun = File(p.join(temp.path, 'bun'))
        ..writeAsStringSync('fake');
      File(p.join(root, 'installed.json')).writeAsStringSync(
        jsonEncode({'version': '../..', 'executable': 'bun'}),
      );
      expect(outsideBun.existsSync(), isTrue);

      final runtime = IoBunRuntime(
        root: root,
        runner: _FakeRunner(
          (_, _) async => const CommandResult(0, stdout: '1.4.2\n'),
        ),
        environment: () async => const {},
        platform: () => const RemotePlatform('darwin', 'arm64'),
        includeSystemFallbacks: false,
      );
      addTearDown(runtime.dispose);
      expect(await runtime.detect(), isNull);
    });

    test('honors BAOCODE_BUN_PATH env var override', () async {
      final temp = Directory.systemTemp.createTempSync('bun-rt-env-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final override = File(p.join(temp.path, 'bun-override'))
        ..writeAsStringSync('#!/bin/sh\necho 1.4.2\n');
      final runtime = IoBunRuntime(
        root: p.join(temp.path, 'bun'),
        runner: _FakeRunner(
          (_, _) async => const CommandResult(0, stdout: '1.4.2\n'),
        ),
        environment: () async => {BunRuntime.envOverrideKey: override.path},
        platform: () => const RemotePlatform('darwin', 'arm64'),
        includeSystemFallbacks: false,
      );
      addTearDown(runtime.dispose);
      final found = await runtime.detect();
      expect(found?.source, BunSource.configured);
      expect(found?.executable, override.path);
    });
  });
}
