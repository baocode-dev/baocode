import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_remote/client.dart';
import 'package:baocode/remote/remote_binaries.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _RealHttp extends HttpOverrides {}

void main() {
  late Directory temp;
  late String sourceDir;
  late String cacheDir;
  late String repoRoot;

  setUp(() async {
    HttpOverrides.global = _RealHttp();
    temp = await Directory.systemTemp.createTemp('remote_bundle_test_');
    sourceDir = p.join(temp.path, 'dist');
    cacheDir = p.join(temp.path, 'cache');
    Directory(sourceDir).createSync(recursive: true);
    repoRoot = Directory.current.path;
  });

  tearDown(() async {
    HttpOverrides.global = null;
    if (temp.existsSync()) await temp.delete(recursive: true);
  });

  Map<String, List<int>> writeFixture({
    String version = '2.0.0-abc123',
    Map<String, List<int>>? payloads,
  }) {
    final raw =
        payloads ??
        {
          'linux-x64': utf8.encode('linux-x64-binary'),
          'linux-arm64': utf8.encode('linux-arm64-binary'),
        };
    final files = <String, Object?>{};
    File(p.join(sourceDir, 'VERSION')).writeAsStringSync('$version\n');
    for (final MapEntry(:key, :value) in raw.entries) {
      final gz = gzip.encode(value);
      final name = 'baocode-server-$key.gz';
      File(p.join(sourceDir, name)).writeAsBytesSync(gz);
      files[key] = {
        'url': 'https://dl.baocode.dev/releases/remote/$version/$name',
        'size': gz.length,
        'sha256': '${crypto.sha256.convert(gz)}',
      };
    }
    File(p.join(sourceDir, 'servers.json'))
        .writeAsStringSync(jsonEncode({'version': version, 'files': files}));
    return raw;
  }

  Uint8List encodeTar(Map<String, Uint8List> entries) {
    final out = BytesBuilder(copy: false);
    for (final MapEntry(:key, :value) in entries.entries) {
      final header = Uint8List(512);
      final name = utf8.encode(key);
      header.setRange(0, name.length, name);
      void octal(int offset, int len, int v) {
        final s = v.toRadixString(8).padLeft(len - 1, '0');
        header.setRange(offset, offset + s.length, ascii.encode(s));
      }

      octal(100, 8, 0x1A4);
      octal(124, 12, value.length);
      for (var i = 148; i < 156; i++) {
        header[i] = 0x20;
      }
      header[156] = 0x30;
      header.setRange(257, 263, ascii.encode('ustar\u0000'));
      header.setRange(263, 265, ascii.encode('00'));
      var sum = 0;
      for (final b in header) {
        sum += b;
      }
      header.setRange(
        148,
        154,
        ascii.encode(sum.toRadixString(8).padLeft(6, '0')),
      );
      header[154] = 0;
      header[155] = 0x20;
      out
        ..add(header)
        ..add(value);
      final pad = (512 - (value.length % 512)) % 512;
      if (pad > 0) out.add(Uint8List(pad));
    }
    out.add(Uint8List(1024));
    return out.takeBytes();
  }

  test('packs, verifies, and imports offline bundle into cacheDir', () async {
    final raw = writeFixture();
    final bundlePath = p.join(
      temp.path,
      'baocode-remote-bundle-2.0.0-abc123.tar',
    );
    final toolPath = p.join(repoRoot, 'tool', 'bundle_remote_servers.dart');

    final dart = Platform.resolvedExecutable.contains('flutter')
        ? 'dart'
        : Platform.resolvedExecutable;
    final pkgConfig = p.join(repoRoot, '.dart_tool', 'package_config.json');
    final pack = await Process.run(dart, [
      '--packages=$pkgConfig',
      toolPath,
      'pack',
      '--from',
      sourceDir,
      '--out',
      bundlePath,
    ], workingDirectory: repoRoot);
    expect(pack.exitCode, 0, reason: '${pack.stdout}\n${pack.stderr}');
    expect(File(bundlePath).existsSync(), isTrue);

    final verify = await Process.run(dart, [
      '--packages=$pkgConfig',
      toolPath,
      'verify',
      bundlePath,
    ], workingDirectory: repoRoot);
    expect(verify.exitCode, 0, reason: '${verify.stdout}\n${verify.stderr}');

    final result = await importRemoteServerBundle(
      bundlePath,
      cacheDir: cacheDir,
      expectedVersion: '2.0.0-abc123',
    );
    expect(result.version, '2.0.0-abc123');
    expect(result.importedPlatforms, containsAll(['linux-x64', 'linux-arm64']));

    final bins = DownloadedServerBinaries.at(
      sourceDir,
      cacheDir: cacheDir,
      offlineOnly: true,
    )!;
    expect(await bins.hasCached('linux-x64'), isTrue);
    expect(bins.isCached('linux-x64'), isTrue);
    expect(await bins.read('linux-x64'), orderedEquals(raw['linux-x64']!));
  });

  test('rejects tampered archive and writes nothing to cacheDir', () async {
    final gz = Uint8List.fromList(gzip.encode(utf8.encode('good')));
    final version = '2.1.0-tamper';
    final manifest = jsonEncode({
      'version': version,
      'files': {
        'linux-x64': {
          'url': 'https://dl.baocode.dev/x.gz',
          'size': gz.length,
          'sha256': '${crypto.sha256.convert(gz)}',
        },
      },
    });
    // Flip 1 byte in payload.
    final badGz = Uint8List.fromList(gz)..[gz.length - 1] ^= 0xFF;
    final tampered = encodeTar({
      'VERSION': Uint8List.fromList(utf8.encode('$version\n')),
      'servers.json': Uint8List.fromList(utf8.encode(manifest)),
      'baocode-server-linux-x64.gz': badGz,
    });
    final bundlePath = p.join(temp.path, 'tampered.tar');
    File(bundlePath).writeAsBytesSync(tampered);

    await expectLater(
      importRemoteServerBundle(bundlePath, cacheDir: cacheDir),
      throwsA(isA<RemoteBundleException>()),
    );
    expect(Directory(p.join(cacheDir, version)).existsSync(), isFalse);
  });

  test('rejects path traversal entries and version mismatch', () async {
    final badPath = encodeTar({
      '../evil': Uint8List.fromList(utf8.encode('pwned')),
    });
    final traversalTar = p.join(temp.path, 'traversal.tar');
    File(traversalTar).writeAsBytesSync(badPath);
    await expectLater(
      importRemoteServerBundle(traversalTar, cacheDir: cacheDir),
      throwsA(isA<RemoteBundleException>()),
    );

    final gz = Uint8List.fromList(gzip.encode(utf8.encode('ok')));
    final verBytes = Uint8List.fromList(utf8.encode('1.0.0\n'));
    final manifestBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'version': '1.0.0',
          'files': {
            'linux-x64': {
              'url': 'https://dl.baocode.dev/x.gz',
              'size': gz.length,
              'sha256': '${crypto.sha256.convert(gz)}',
            },
          },
        }),
      ),
    );
    final sumsBytes = Uint8List.fromList(
      utf8.encode(
        '${crypto.sha256.convert(verBytes)}  VERSION\n'
        '${crypto.sha256.convert(manifestBytes)}  servers.json\n'
        '${crypto.sha256.convert(gz)}  baocode-server-linux-x64.gz\n',
      ),
    );
    final validTar = encodeTar({
      'VERSION': verBytes,
      'servers.json': manifestBytes,
      'SHA256SUMS': sumsBytes,
      'baocode-server-linux-x64.gz': gz,
    });
    final mismatchPath = p.join(temp.path, 'mismatch.tar');
    File(mismatchPath).writeAsBytesSync(validTar);
    await expectLater(
      importRemoteServerBundle(
        mismatchPath,
        cacheDir: cacheDir,
        expectedVersion: '9.9.9',
      ),
      throwsA(
        isA<RemoteBundleException>().having(
          (e) => e.message,
          'message',
          contains('does not match expected'),
        ),
      ),
    );
  });

  Uint8List encodeTarEntry(
    String key,
    Uint8List value, {
    int typeFlag = 0x30,
    String? sizeOverride,
  }) {
    final out = BytesBuilder(copy: false);
    final header = Uint8List(512);
    final name = utf8.encode(key);
    header.setRange(0, name.length, name);
    void octal(int offset, int len, int v) {
      final s = v.toRadixString(8).padLeft(len - 1, '0');
      header.setRange(offset, offset + s.length, ascii.encode(s));
    }

    octal(100, 8, 0x1A4);
    if (sizeOverride != null) {
      header.setRange(
        124,
        124 + sizeOverride.length,
        ascii.encode(sizeOverride),
      );
    } else {
      octal(124, 12, value.length);
    }
    for (var i = 148; i < 156; i++) {
      header[i] = 0x20;
    }
    header[156] = typeFlag;
    header.setRange(257, 263, ascii.encode('ustar\u0000'));
    header.setRange(263, 265, ascii.encode('00'));
    var sum = 0;
    for (final b in header) {
      sum += b;
    }
    header.setRange(
      148,
      154,
      ascii.encode(sum.toRadixString(8).padLeft(6, '0')),
    );
    header[154] = 0;
    header[155] = 0x20;
    out
      ..add(header)
      ..add(value);
    final pad = (512 - (value.length % 512)) % 512;
    if (pad > 0) out.add(Uint8List(pad));
    return out.takeBytes();
  }

  test('rejects symlink, hardlink, duplicate, negative octal, missing SHA256SUMS, and invalid platform', () async {
    Future<void> expectRejected(String name, Uint8List bytes) async {
      final path = p.join(temp.path, name);
      File(path).writeAsBytesSync(bytes);
      await expectLater(
        importRemoteServerBundle(path, cacheDir: cacheDir),
        throwsA(isA<RemoteBundleException>()),
        reason: 'expected $name to be rejected',
      );
    }

    final trailer = Uint8List(1024);
    // Symlink ('2')
    final symlinkTar =
        (BytesBuilder(copy: false)
              ..add(encodeTarEntry('link', Uint8List(0), typeFlag: 0x32))
              ..add(trailer))
            .takeBytes();
    await expectRejected('symlink.tar', symlinkTar);

    // Hardlink ('1')
    final hardlinkTar =
        (BytesBuilder(copy: false)
              ..add(encodeTarEntry('hardlink', Uint8List(0), typeFlag: 0x31))
              ..add(trailer))
            .takeBytes();
    await expectRejected('hardlink.tar', hardlinkTar);

    // Duplicate entry
    final dupTar =
        (BytesBuilder(copy: false)
              ..add(
                encodeTarEntry(
                  'VERSION',
                  Uint8List.fromList(utf8.encode('1.0.0\n')),
                ),
              )
              ..add(
                encodeTarEntry(
                  'VERSION',
                  Uint8List.fromList(utf8.encode('1.0.0\n')),
                ),
              )
              ..add(trailer))
            .takeBytes();
    await expectRejected('dup.tar', dupTar);

    // Negative octal size
    final negTar =
        (BytesBuilder(copy: false)
              ..add(
                encodeTarEntry('VERSION', Uint8List(0), sizeOverride: '-0001'),
              )
              ..add(trailer))
            .takeBytes();
    await expectRejected('neg.tar', negTar);

    // Missing mandatory SHA256SUMS
    final gz = Uint8List.fromList(gzip.encode(utf8.encode('ok')));
    final noSumsTar = encodeTar({
      'VERSION': Uint8List.fromList(utf8.encode('1.0.0\n')),
      'servers.json': Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'version': '1.0.0',
            'files': {
              'linux-x64': {
                'url': 'https://dl.baocode.dev/x.gz',
                'size': gz.length,
                'sha256': '${crypto.sha256.convert(gz)}',
              },
            },
          }),
        ),
      ),
      'baocode-server-linux-x64.gz': gz,
    });
    await expectRejected('nosums.tar', noSumsTar);

    // Unknown platform in manifest
    final verBytes = Uint8List.fromList(utf8.encode('1.0.0\n'));
    final badManifestBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'version': '1.0.0',
          'files': {
            'evil-../../x64': {
              'url': 'https://dl.baocode.dev/x.gz',
              'size': gz.length,
              'sha256': '${crypto.sha256.convert(gz)}',
            },
          },
        }),
      ),
    );
    final badSums = Uint8List.fromList(
      utf8.encode(
        '${crypto.sha256.convert(verBytes)}  VERSION\n'
        '${crypto.sha256.convert(badManifestBytes)}  servers.json\n',
      ),
    );
    await expectRejected(
      'badplatform.tar',
      encodeTar({
        'VERSION': verBytes,
        'servers.json': badManifestBytes,
        'SHA256SUMS': badSums,
      }),
    );

    // Version containing '..'
    final dotdotVer = Uint8List.fromList(utf8.encode('1..0\n'));
    final dotdotManifest = Uint8List.fromList(
      utf8.encode(jsonEncode({'version': '1..0', 'files': {}})),
    );
    await expectRejected(
      'dotdot.tar',
      encodeTar({
        'VERSION': dotdotVer,
        'servers.json': dotdotManifest,
        'SHA256SUMS': Uint8List.fromList(
          utf8.encode(
            '${crypto.sha256.convert(dotdotVer)}  VERSION\n'
            '${crypto.sha256.convert(dotdotManifest)}  servers.json\n',
          ),
        ),
      }),
    );
  });

  test(
    'precachePlatforms downloads and offlineOnly fails cleanly on miss',
    () async {
      final raw = utf8.encode('precache-me');
      final gz = gzip.encode(raw);
      final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => httpServer.close(force: true));
      var requests = 0;
      httpServer.listen((req) async {
        requests++;
        req.response.add(gz);
        await req.response.close();
      });

      final bins = DownloadedServerBinaries('3.0.0', {
        'linux-x64': ServerDownload(
          url: Uri.parse('http://127.0.0.1:${httpServer.port}/x64.gz'),
          size: gz.length,
          sha256: '${crypto.sha256.convert(gz)}',
        ),
      }, cacheDir: cacheDir);
      final progress = <String>[];
      final res = await bins.precachePlatforms([
        'linux-x64',
        'linux-riscv64',
      ], onProgress: (plat, done, total) => progress.add('$plat:$done/$total'));
      expect(res, {'linux-x64': true, 'linux-riscv64': false});
      expect(progress, ['linux-x64:1/2', 'linux-riscv64:2/2']);
      expect(requests, 1);

      final offlineMiss = DownloadedServerBinaries(
        '3.0.0',
        {
          'linux-arm64': ServerDownload(
            url: Uri.parse('http://127.0.0.1:${httpServer.port}/arm64.gz'),
            size: gz.length,
            sha256: '${crypto.sha256.convert(gz)}',
          ),
        },
        cacheDir: cacheDir,
        offlineOnly: true,
      );
      await expectLater(
        offlineMiss.readGzipped('linux-arm64'),
        throwsA(isA<SshConnectException>()),
      );
      expect(requests, 1);
    },
  );
}
