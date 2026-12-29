import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/network/network_proxy_io.dart';
import 'package:baocode/network/proxy_settings.dart';
import 'package:baocode/voice/tinyasr_model_manager.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeCdnServer {
  _FakeCdnServer._(this.server, this.artifacts, this.unpackedBytes);

  final HttpServer server;
  final Map<String, List<int>> artifacts;
  final Map<String, List<int>> unpackedBytes;
  final List<String> requestedPaths = [];
  bool corruptManifestSha = false;
  bool omitManifestSha = false;
  bool nonStringPublishedAt = false;
  bool corruptArtifactBytes = false;
  String? redirectLatestTo;
  String? redirectArtifactTo;
  int sameOriginRedirectHops = 0;
  Completer<void>? slowArtifactGate;
  String? slowArtifactName;

  String get baseUrl => 'http://127.0.0.1:${server.port}/models/tinyasr/';
  String get latestUrl => '${baseUrl}latest.json';

  static Future<_FakeCdnServer> start() async {
    final unpacked = <String, List<int>>{
      'tinylid.bin': utf8.encode('TINYLID-FAKE-DATA-${'L' * 2048}'),
      'silero_vad.onnx': utf8.encode('SILERO-VAD-FAKE-DATA-${'V' * 1024}'),
      'tinypar.tpar': utf8.encode('TINYPAR-FAKE-DATA-${'P' * 512}'),
      'zh.tzf': utf8.encode('ZH-MODEL-FAKE-DATA-${'Z' * 4096}'),
      'en-ru-uk.tzf': utf8.encode('EN-MODEL-FAKE-DATA-${'E' * 4096}'),
      'vi.tzf': utf8.encode('VI-MODEL-FAKE-DATA-${'I' * 3072}'),
    };
    final gz = <String, List<int>>{
      for (final entry in unpacked.entries)
        '${entry.key}.gz': gzip.encode(entry.value),
    };

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final cdn = _FakeCdnServer._(server, gz, unpacked);
    server.listen(cdn._handle);
    return cdn;
  }

  Map<String, Object?> _artifactJson(
    String gzFile, {
    String? name,
    List<String>? langs,
  }) {
    final unpackedFile = gzFile.substring(0, gzFile.length - 3);
    final gzBytes = artifacts[gzFile]!;
    final rawBytes = unpackedBytes[unpackedFile]!;
    return {
      'file': gzFile,
      'unpackedFile': unpackedFile,
      'name': ?name,
      'langs': ?langs,
      'size': gzBytes.length,
      'unpackedSize': rawBytes.length,
      'sha256': sha256.convert(gzBytes).toString(),
    };
  }

  List<int> _manifestBytes() {
    final manifest = {
      'schemaVersion': 1,
      'version': '8bdecc4d2bdd',
      'upstreamRepo': 'https://github.com/dkaraush/tinyasr',
      'upstreamCommit': '8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0',
      'baseUrl': '${baseUrl}8bdecc4d2bdd/',
      'core': {
        'tinylid': _artifactJson('tinylid.bin.gz'),
        'vad': _artifactJson('silero_vad.onnx.gz'),
        'paragraph': _artifactJson('tinypar.tpar.gz'),
      },
      'models': [
        _artifactJson(
          'en-ru-uk.tzf.gz',
          name: 'English, Russian, Ukrainian',
          langs: ['en', 'ru', 'uk'],
        ),
        _artifactJson(
          'zh.tzf.gz',
          name: 'Chinese',
          langs: ['zh-Hans', 'zh-Hant'],
        ),
        _artifactJson('vi.tzf.gz', name: 'Vietnamese', langs: ['vi']),
      ],
      'languageMap': {
        'en': 'en-ru-uk.tzf.gz',
        'ru': 'en-ru-uk.tzf.gz',
        'uk': 'en-ru-uk.tzf.gz',
        'zh': 'zh.tzf.gz',
        'vi': 'vi.tzf.gz',
      },
      'codeAliases': {
        'nn': 'no-Nynorsk',
        'kmr': 'ku-Kurmanji',
        'ckb': 'ku-Sorani',
      },
      'lid': {
        'thresholds': [
          [1, 0.85],
          [2, 0.75],
          [5, 0.6],
        ],
        'moveThreshold': 0.4,
      },
    };
    return utf8.encode(jsonEncode(manifest));
  }

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    requestedPaths.add(path);

    if (path == '/models/tinyasr/latest.json') {
      if (redirectLatestTo != null) {
        req.response
          ..statusCode = HttpStatus.found
          ..headers.set(HttpHeaders.locationHeader, redirectLatestTo!);
        await req.response.close();
        return;
      }
      if (sameOriginRedirectHops > 0) {
        req.response
          ..statusCode = HttpStatus.movedPermanently
          ..headers.set(
            HttpHeaders.locationHeader,
            '/models/tinyasr/hop/${sameOriginRedirectHops - 1}',
          );
        await req.response.close();
        return;
      }
      final manifestBytes = _manifestBytes();
      final latestSha = corruptManifestSha
          ? '0' * 64
          : sha256.convert(manifestBytes).toString();
      final payload = <String, Object?>{
        'schemaVersion': 1,
        'version': '8bdecc4d2bdd',
        'manifestUrl': '${baseUrl}8bdecc4d2bdd/manifest.json',
        if (!omitManifestSha) 'manifestSha256': latestSha,
        'upstreamRepo': 'https://github.com/dkaraush/tinyasr',
        'upstreamCommit': '8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0',
        'publishedAt': nonStringPublishedAt
            ? 1234567890
            : '2026-12-29T12:00:00.000Z',
      };
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(payload));
      await req.response.close();
      return;
    }

    if (path.startsWith('/models/tinyasr/hop/')) {
      final remaining = int.tryParse(path.split('/').last) ?? 0;
      if (remaining > 0) {
        req.response
          ..statusCode = HttpStatus.found
          ..headers.set(
            HttpHeaders.locationHeader,
            '/models/tinyasr/hop/${remaining - 1}',
          );
        await req.response.close();
        return;
      }
      final manifestBytes = _manifestBytes();
      final body = jsonEncode({
        'schemaVersion': 1,
        'version': '8bdecc4d2bdd',
        'manifestUrl': '${baseUrl}8bdecc4d2bdd/manifest.json',
        'manifestSha256': sha256.convert(manifestBytes).toString(),
        'upstreamRepo': 'https://github.com/dkaraush/tinyasr',
        'upstreamCommit': '8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0',
        'publishedAt': '2026-12-29T12:00:00.000Z',
      });
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(body);
      await req.response.close();
      return;
    }

    if (path == '/models/tinyasr/8bdecc4d2bdd/manifest.json') {
      final bytes = _manifestBytes();
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..add(bytes);
      await req.response.close();
      return;
    }

    const prefix = '/models/tinyasr/8bdecc4d2bdd/';
    if (path.startsWith(prefix)) {
      if (redirectArtifactTo != null) {
        req.response
          ..statusCode = HttpStatus.temporaryRedirect
          ..headers.set(HttpHeaders.locationHeader, redirectArtifactTo!);
        await req.response.close();
        return;
      }
      final file = path.substring(prefix.length);
      final bytes = artifacts[file];
      if (bytes != null) {
        final payload = corruptArtifactBytes
            ? [...bytes.sublist(0, bytes.length - 1), bytes.last ^ 0xff]
            : bytes;
        req.response.statusCode = HttpStatus.ok;
        req.response.contentLength = payload.length;
        if (slowArtifactName == file && slowArtifactGate != null) {
          final split = payload.length ~/ 2;
          req.response.add(payload.sublist(0, split));
          await req.response.flush();
          await slowArtifactGate!.future;
          try {
            req.response.add(payload.sublist(split));
            await req.response.close();
          } on Object {
            // Client may have aborted due to cancellation.
          }
          return;
        }
        req.response.add(payload);
        await req.response.close();
        return;
      }
    }

    req.response.statusCode = HttpStatus.notFound;
    await req.response.close();
  }

  Future<void> close() => server.close(force: true);
}

void main() {
  late Directory tempDir;
  late _FakeCdnServer cdn;
  HttpOverrides? savedOverrides;

  setUp(() async {
    savedOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    tempDir = await Directory.systemTemp.createTemp('baocode-tinyasr-mgr-');
    cdn = await _FakeCdnServer.start();
  });

  tearDown(() async {
    HttpOverrides.global = savedOverrides;
    await cdn.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('minimal first download fetches only core + UI language model, verifies sha256, and unpacks atomically', () async {
    final progressEvents = <VoiceDownloadProgress>[];
    var resolveProxyCalls = 0;

    final manager = TinyAsrModelManager(
      modelsDir: tempDir.path,
      latestUrl: cdn.latestUrl,
      allowInsecureLoopback: true,
      resolveProxy: () async => resolveProxyCalls++,
    );

    final ready = await manager.ensureCoreAndLanguage(
      uiLocaleTag: 'zh-CN',
      onProgress: progressEvents.add,
    );

    expect(ready.initialLanguage, 'zh');
    expect(p.basename(ready.tinylidPath), 'tinylid.bin');
    expect(p.basename(ready.vadPath), 'silero_vad.onnx');
    expect(p.basename(ready.paragraphPath), 'tinypar.tpar');
    expect(p.basename(ready.asrPath), 'zh.tzf');

    // Verify unpacked contents match original raw payloads exactly.
    expect(
      await File(ready.asrPath).readAsBytes(),
      cdn.unpackedBytes['zh.tzf'],
    );
    expect(
      await File(ready.tinylidPath).readAsBytes(),
      cdn.unpackedBytes['tinylid.bin'],
    );

    // Minimal first download must NOT download unrelated language models.
    expect(cdn.requestedPaths, isNot(contains(endsWith('en-ru-uk.tzf.gz'))));
    expect(cdn.requestedPaths, isNot(contains(endsWith('vi.tzf.gz'))));
    expect(progressEvents, isNotEmpty);
    expect(resolveProxyCalls, greaterThanOrEqualTo(6));

    // No leftover .tmp files in cache directory.
    final leftovers = tempDir
        .listSync()
        .where((e) => e.path.endsWith('.tmp'))
        .toList();
    expect(leftovers, isEmpty);

    // Cached offline: second call makes zero extra HTTP requests.
    final countBefore = cdn.requestedPaths.length;
    final cached = await manager.ensureCoreAndLanguage(uiLocaleTag: 'zh-CN');
    expect(cached.asrPath, ready.asrPath);
    expect(cdn.requestedPaths.length, countBefore);
  });

  test('routes download requests through BaoCode NetworkProxy (resolve + findProxy)', () async {
    // Spin up a real local HTTP proxy that forwards requests to our CDN and
    // records every proxied URL to prove HttpClient used NetworkProxy.findProxy.
    final proxiedUris = <Uri>[];
    final proxyServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    proxyServer.listen((req) async {
      proxiedUris.add(req.uri);
      final upstream = HttpClient();
      try {
        final localUri = req.uri.replace(host: '127.0.0.1');
        final fwd = await upstream.getUrl(localUri);
        final upstreamRes = await fwd.close();
        req.response.statusCode = upstreamRes.statusCode;
        await upstreamRes.pipe(req.response);
      } catch (_) {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
      } finally {
        upstream.close(force: true);
      }
    });

    final savedProxy = NetworkProxy.instance;
    var systemReads = 0;
    NetworkProxy.instance = NetworkProxy(
      system: () async {
        systemReads++;
        return ProxyRoute.manual(ProxyServer('127.0.0.1', proxyServer.port));
      },
      environment: () async => const {},
    );

    try {
      // Use a non-loopback hostname resolved via our manual proxy so
      // ProxyRoute.manual routes it to proxyServer instead of bypassing loopback.
      // Instead, test findProxy directly AND via real proxy for a non-loopback URL.
      final manager = TinyAsrModelManager(
        modelsDir: tempDir.path,
        latestUrl:
            'http://127.0.0.1:${cdn.server.port}/models/tinyasr/latest.json',
        allowInsecureLoopback: true,
      );
      // Trigger resolve() + defaultProxiedHttpClient().
      final manifest = await manager.getManifest();
      expect(manifest.version, '8bdecc4d2bdd');
      expect(systemReads, greaterThanOrEqualTo(1));
      expect(
        NetworkProxy.instance.findProxy(
          Uri.parse('https://dl.baocode.dev/models/tinyasr/latest.json'),
        ),
        'PROXY 127.0.0.1:${proxyServer.port}',
      );

      // Verify the default client factory truly uses NetworkProxy.instance.findProxy
      // by requesting a non-loopback URL through defaultProxiedHttpClient() and
      // receiving a 200 OK proxied back from our CDN server.
      final client = TinyAsrModelManager.defaultProxiedHttpClient();
      try {
        final target = Uri.parse(
          'http://cdn.tinyasr.invalid:${cdn.server.port}/models/tinyasr/latest.json',
        );
        final req = await client.getUrl(target);
        final res = await req.close();
        expect(res.statusCode, HttpStatus.ok);
        final body = await utf8.decodeStream(res);
        expect(body, contains('8bdecc4d2bdd'));
      } finally {
        client.close(force: true);
      }
      expect(proxiedUris.any((u) => u.host == 'cdn.tinyasr.invalid'), isTrue);
    } finally {
      NetworkProxy.instance = savedProxy;
      await proxyServer.close(force: true);
    }
  });

  test('rejects manifest.json when manifestSha256 mismatches', () async {
    cdn.corruptManifestSha = true;
    final manager = TinyAsrModelManager(
      modelsDir: tempDir.path,
      latestUrl: cdn.latestUrl,
      allowInsecureLoopback: true,
      resolveProxy: () async {},
    );
    await expectLater(
      manager.getManifest(),
      throwsA(
        isA<VoiceModelException>().having(
          (e) => e.message,
          'message',
          contains('checksum mismatch'),
        ),
      ),
    );
  });

  test(
    'rejects corrupted artifact sha256 and leaves no files behind',
    () async {
      final manager = TinyAsrModelManager(
        modelsDir: tempDir.path,
        latestUrl: cdn.latestUrl,
        allowInsecureLoopback: true,
        resolveProxy: () async {},
      );
      final manifest = await manager.getManifest();
      cdn.corruptArtifactBytes = true;

      await expectLater(
        manager.ensureArtifact(manifest, manifest.vad, displayName: 'VAD'),
        throwsA(
          isA<VoiceModelException>().having(
            (e) => e.message,
            'message',
            contains('SHA-256 mismatch'),
          ),
        ),
      );
      expect(
        File(p.join(tempDir.path, 'silero_vad.onnx')).existsSync(),
        isFalse,
      );
      expect(tempDir.listSync().where((e) => e.path.endsWith('.tmp')), isEmpty);
    },
  );

  test(
    'single-flight deduplicates concurrent downloads of same model',
    () async {
      final gate = Completer<void>();
      cdn.slowArtifactName = 'en-ru-uk.tzf.gz';
      cdn.slowArtifactGate = gate;

      final manager = TinyAsrModelManager(
        modelsDir: tempDir.path,
        latestUrl: cdn.latestUrl,
        allowInsecureLoopback: true,
        resolveProxy: () async {},
      );
      await manager.getManifest();
      cdn.requestedPaths.clear();

      final f1 = manager.ensureLanguageModel('en');
      final f2 = manager.ensureLanguageModel('en');
      final f3 = manager.ensureLanguageModel(
        'ru',
      ); // maps to same en-ru-uk.tzf.gz

      await Future<void>.delayed(const Duration(milliseconds: 50));
      gate.complete();

      final results = await Future.wait([f1, f2, f3]);
      expect(results[0]!.path, results[1]!.path);
      expect(results[1]!.path, results[2]!.path);
      final modelHits = cdn.requestedPaths
          .where((path) => path.endsWith('en-ru-uk.tzf.gz'))
          .length;
      expect(modelHits, 1);
    },
  );

  test('cancellation aborts in-flight download and cleans tmp files', () async {
    final gate = Completer<void>();
    cdn.slowArtifactName = 'vi.tzf.gz';
    cdn.slowArtifactGate = gate;

    final manager = TinyAsrModelManager(
      modelsDir: tempDir.path,
      latestUrl: cdn.latestUrl,
      allowInsecureLoopback: true,
      resolveProxy: () async {},
    );
    await manager.getManifest();

    final token = VoiceDownloadCancelToken();
    final future = manager.ensureLanguageModel('vi', cancel: token);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    token.cancel();

    await expectLater(
      future,
      throwsA(
        isA<VoiceModelException>().having(
          (e) => e.cancelled,
          'cancelled',
          true,
        ),
      ),
    );
    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(File(p.join(tempDir.path, 'vi.tzf')).existsSync(), isFalse);
    expect(tempDir.listSync().where((e) => e.path.endsWith('.tmp')), isEmpty);
  });

  test(
    'detects truncated/corrupt cached file and re-downloads cleanly',
    () async {
      final manager = TinyAsrModelManager(
        modelsDir: tempDir.path,
        latestUrl: cdn.latestUrl,
        allowInsecureLoopback: true,
        resolveProxy: () async {},
      );
      final first = await manager.ensureLanguageModel('vi');
      expect(first, isNotNull);

      // Truncate cached model on disk.
      await File(first!.path).writeAsBytes([1, 2, 3]);
      cdn.requestedPaths.clear();

      final repaired = await manager.ensureLanguageModel('vi');
      expect(
        await File(repaired!.path).readAsBytes(),
        cdn.unpackedBytes['vi.tzf'],
      );
      expect(
        cdn.requestedPaths.where((path) => path.endsWith('vi.tzf.gz')).length,
        1,
      );
    },
  );

  test('rejects path traversal, Windows drive/ADS filenames, oversize/negative sizes, and non-HTTPS URLs', () {
    expect(isSafeModelFilename('../secret.tzf.gz'), isFalse);
    expect(isSafeModelFilename('sub/zh.tzf.gz'), isFalse);
    expect(isSafeModelFilename(r'sub\zh.tzf.gz'), isFalse);
    expect(isSafeModelFilename('.hidden.gz'), isFalse);
    expect(isSafeModelFilename('D:evil.tzf'), isFalse);
    expect(isSafeModelFilename('zh.tzf:ads'), isFalse);
    expect(isSafeModelFilename('a..b.tzf'), isFalse);
    expect(isSafeModelFilename('zh.tzf.gz'), isTrue);
    expect(isSafeModelFilename('en-ru-uk.tzf.gz'), isTrue);
    expect(isSafeModelFilename('silero_vad.onnx.gz'), isTrue);

    final validSha = 'a' * 64;
    expect(
      () => TinyAsrArtifact.fromJson({
        'file': 'D:evil.tzf.gz',
        'unpackedFile': 'D:evil.tzf',
        'size': 10,
        'unpackedSize': 20,
        'sha256': validSha,
      }),
      throwsA(isA<VoiceModelException>()),
    );
    expect(
      () => TinyAsrArtifact.fromJson({
        'file': 'zh.tzf.gz',
        'unpackedFile': 'zh.tzf',
        'size': -1,
        'unpackedSize': 20,
        'sha256': validSha,
      }),
      throwsA(isA<VoiceModelException>()),
    );
    expect(
      () => TinyAsrArtifact.fromJson({
        'file': 'zh.tzf.gz',
        'unpackedFile': 'zh.tzf',
        'size': 10,
        'unpackedSize': maxTinyAsrArtifactBytes + 1,
        'sha256': validSha,
      }),
      throwsA(isA<VoiceModelException>()),
    );

    final insecureManager = TinyAsrModelManager(
      modelsDir: tempDir.path,
      latestUrl: 'http://example.com/models/tinyasr/latest.json',
      allowInsecureLoopback: false,
      resolveProxy: () async {},
    );
    expect(
      () => insecureManager.getManifest(),
      throwsA(
        isA<VoiceModelException>().having(
          (e) => e.message,
          'message',
          contains('HTTPS'),
        ),
      ),
    );
  });

  test('rejects cross-origin 3xx redirects, enforces hop limit, and requires manifestSha256', () async {
    // Spin up a second loopback origin (different port) as an attacker host.
    final evilServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var evilHits = 0;
    evilServer.listen((req) async {
      evilHits++;
      req.response
        ..statusCode = HttpStatus.ok
        ..write('evil');
      await req.response.close();
    });
    addTearDown(() => evilServer.close(force: true));

    final manager = TinyAsrModelManager(
      modelsDir: tempDir.path,
      latestUrl: cdn.latestUrl,
      allowInsecureLoopback: true,
      resolveProxy: () async {},
    );

    // 1. Cross-origin 302 on latest.json must be blocked before contacting target.
    cdn.redirectLatestTo = 'http://127.0.0.1:${evilServer.port}/hijacked.json';
    await expectLater(
      manager.getManifest(),
      throwsA(
        isA<VoiceModelException>().having(
          (e) => e.message,
          'message',
          contains('escaped CDN origin'),
        ),
      ),
    );
    expect(evilHits, 0);
    cdn.redirectLatestTo = null;

    // 2. Missing manifestSha256 in latest.json is rejected.
    cdn.omitManifestSha = true;
    await expectLater(
      manager.getManifest(),
      throwsA(
        isA<VoiceModelException>().having(
          (e) => e.message,
          'message',
          contains('manifestSha256'),
        ),
      ),
    );
    cdn.omitManifestSha = false;

    // 3. Non-String publishedAt in latest.json is safely ignored (no cast throw).
    cdn.nonStringPublishedAt = true;
    final manifest = await manager.getManifest();
    expect(manifest.version, '8bdecc4d2bdd');
    cdn.nonStringPublishedAt = false;

    // 4. Cross-origin 307 on artifact download is blocked.
    cdn.redirectArtifactTo = 'http://127.0.0.1:${evilServer.port}/evil.tzf.gz';
    await expectLater(
      manager.ensureArtifact(manifest, manifest.vad, displayName: 'VAD'),
      throwsA(
        isA<VoiceModelException>().having(
          (e) => e.message,
          'message',
          contains('escaped CDN origin'),
        ),
      ),
    );
    expect(evilHits, 0);
    cdn.redirectArtifactTo = null;

    // 5. Same-origin redirect within hop limit succeeds; exceeding limit fails.
    final hopManager = TinyAsrModelManager(
      modelsDir: tempDir.path,
      latestUrl: cdn.latestUrl,
      allowInsecureLoopback: true,
      resolveProxy: () async {},
    );
    cdn.sameOriginRedirectHops = 2;
    final redirectedManifest = await hopManager.getManifest(forceRefresh: true);
    expect(redirectedManifest.version, '8bdecc4d2bdd');

    cdn.sameOriginRedirectHops = 5;
    final freshDir = await Directory.systemTemp.createTemp(
      'baocode-tinyasr-hops-',
    );
    addTearDown(() => freshDir.delete(recursive: true));
    final tooManyHopsManager = TinyAsrModelManager(
      modelsDir: freshDir.path,
      latestUrl: cdn.latestUrl,
      allowInsecureLoopback: true,
      resolveProxy: () async {},
    );
    await expectLater(
      tooManyHopsManager.getManifest(),
      throwsA(
        isA<VoiceModelException>().having(
          (e) => e.message,
          'message',
          contains('Too many redirects'),
        ),
      ),
    );
    cdn.sameOriginRedirectHops = 0;
  });
}
