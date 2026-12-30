import 'dart:convert';
import 'dart:io';

import 'package:baocode/link/link_platform_io.dart';
import 'package:baocode/link/windows_private_acl_io.dart';
import 'package:baocode/network/network_proxy_io.dart';
import 'package:baocode/network/proxy_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'IoLinkPlatform.write stores private key with 0600 permissions and no temp '
    'leftovers',
    () async {
      final dir = await Directory.systemTemp.createTemp('link_plat_io_test');
      addTearDown(() => dir.delete(recursive: true));
      final target = p.join(dir.path, 'state', 'mobile.json');
      final platform = IoLinkPlatform(path: target);

      await platform.write({
        'version': 2,
        'identity': {'privateKey': 'secret'},
      });

      final file = File(target);
      expect(await file.exists(), isTrue);
      final entries = await file.parent.list().toList();
      expect(entries.map((e) => p.basename(e.path)), ['mobile.json']);
      if (!Platform.isWindows) {
        final mode = (await file.stat()).mode & 0x1ff;
        expect(mode, 0x180);
      }
      final readBack = await platform.read();
      expect(readBack['version'], 2);
    },
  );

  test('IoLinkPlatform.branchOf returns cached value immediately and refreshes '
      'HEAD asynchronously', () async {
    final dir = await Directory.systemTemp.createTemp('link_branch_test');
    addTearDown(() => dir.delete(recursive: true));
    final gitDir = Directory(p.join(dir.path, '.git'));
    await gitDir.create(recursive: true);
    await File(p.join(gitDir.path, 'HEAD'))
        .writeAsString('ref: refs/heads/feat/async-head\n');

    var notified = 0;
    final platform = IoLinkPlatform(onBranchUpdated: () => notified++);
    // Cold miss returns null synchronously without blocking on disk I/O.
    expect(platform.branchOf(dir.path), isNull);
    for (var i = 0; i < 50 && platform.branchOf(dir.path) == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(platform.branchOf(dir.path), 'feat/async-head');
    expect(notified, greaterThanOrEqualTo(1));

    // Worktree .git file pointing at a separate gitdir with detached HEAD.
    final worktree = await Directory.systemTemp.createTemp('link_wt_test');
    addTearDown(() => worktree.delete(recursive: true));
    final meta = Directory(p.join(dir.path, '.git', 'worktrees', 'wt1'));
    await meta.create(recursive: true);
    await File(p.join(meta.path, 'HEAD'))
        .writeAsString('0123456789abcdef0123456789abcdef01234567\n');
    await File(p.join(worktree.path, '.git'))
        .writeAsString('gitdir: ${meta.path}\n');

    expect(platform.branchOf(worktree.path), isNull);
    for (var i = 0; i < 50 && platform.branchOf(worktree.path) == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(platform.branchOf(worktree.path), '0123456');
  });

  test('resolveRelayProxyUrl forwards HTTP(S) proxy, honors NO_PROXY, and '
      'filters non-HTTP schemes', () {
    const proxy = ProxyServer('127.0.0.1', 7890);
    const route = ProxyRoute(
      source: ProxySource.manual,
      http: proxy,
      https: proxy,
      bypass: ['corp.internal', '.local.relay', '10.0.0.0/8'],
    );

    expect(
      IoLinkPlatform.resolveRelayProxyUrl(route, ['https://relay.example.com']),
      'http://127.0.0.1:7890',
    );
    expect(
      IoLinkPlatform.resolveRelayProxyUrl(route, ['https://corp.internal']),
      isNull,
    );
    expect(
      IoLinkPlatform.resolveRelayProxyUrl(route, ['https://node.local.relay']),
      isNull,
    );
    expect(
      IoLinkPlatform.resolveRelayProxyUrl(route, ['https://10.1.2.3']),
      isNull,
    );
    expect(
      IoLinkPlatform.resolveRelayProxyUrl(route, ['http://127.0.0.1:8080']),
      isNull,
    );
    expect(
      IoLinkPlatform.resolveRelayProxyUrl(const ProxyRoute.direct(), [
        'https://relay.example.com',
      ]),
      isNull,
    );
    expect(IoLinkPlatform.resolveRelayProxyUrl(route, const []), isNull);

    expect(
      IoLinkPlatform.sanitizeHttpProxyUrl('http://127.0.0.1:7890'),
      'http://127.0.0.1:7890',
    );
    expect(
      IoLinkPlatform.sanitizeHttpProxyUrl('https://proxy.example.com:8443'),
      'https://proxy.example.com:8443',
    );
    expect(
      IoLinkPlatform.sanitizeHttpProxyUrl('socks5://127.0.0.1:1080'),
      isNull,
    );
    expect(
      IoLinkPlatform.sanitizeHttpProxyUrl('socks5h://127.0.0.1:1080'),
      isNull,
    );
    expect(IoLinkPlatform.sanitizeHttpProxyUrl('ftp://proxy:21'), isNull);
    expect(IoLinkPlatform.sanitizeHttpProxyUrl(''), isNull);
    expect(IoLinkPlatform.sanitizeHttpProxyUrl(null), isNull);
  });

  test('isUnsupportedPermissionError recognizes exFAT/FAT/vfat errors without '
      'swallowing real permission denials', () {
    expect(
      IoLinkPlatform.isUnsupportedPermissionError(
        'chmod: Unable to change file mode: Operation not supported',
        isWindows: false,
      ),
      isTrue,
    );
    expect(
      IoLinkPlatform.isUnsupportedPermissionError(
        'chmod: changing permissions: Invalid argument',
        isWindows: false,
      ),
      isFalse,
    );
    expect(
      IoLinkPlatform.isUnsupportedPermissionError(
        'chmod: changing permissions: Function not implemented',
        isWindows: false,
      ),
      isTrue,
    );
    expect(
      IoLinkPlatform.isUnsupportedPermissionError(
        'chmod: Operation not permitted',
        isWindows: false,
      ),
      isFalse,
    );
    expect(
      IoLinkPlatform.isUnsupportedPermissionError(
        'chmod: Permission denied',
        isWindows: false,
      ),
      isFalse,
    );
    expect(
      IoLinkPlatform.isUnsupportedPermissionError(
        'Incorrect function.',
        isWindows: true,
      ),
      isTrue,
    );
    expect(
      IoLinkPlatform.isUnsupportedPermissionError(
        'The parameter is incorrect.',
        isWindows: true,
      ),
      isFalse,
    );
    expect(
      IoLinkPlatform.isUnsupportedPermissionError(
        'Invalid parameter',
        isWindows: true,
      ),
      isFalse,
    );
    expect(
      IoLinkPlatform.isUnsupportedPermissionError(
        'Access is denied.',
        isWindows: true,
      ),
      isFalse,
    );
    expect(
      IoLinkPlatform.isUnsupportedPermissionError('功能不正确。', isWindows: true),
      isTrue,
    );
    expect(
      IoLinkPlatform.isUnsupportedPermissionError('不支持该请求。', isWindows: true),
      isTrue,
    );
    // Broad Chinese "不支持" (e.g. parameter/syntax error) must NOT fail open.
    expect(
      IoLinkPlatform.isUnsupportedPermissionError('该参数不支持。', isWindows: true),
      isFalse,
    );
    expect(IoLinkPlatform.isWindowsAccessDeniedOutput('拒绝访问。'), isTrue);
    expect(IoLinkPlatform.isUnsupportedWindowsAclErrorCode(1), isTrue);
    expect(IoLinkPlatform.isUnsupportedWindowsAclErrorCode(50), isTrue);
    expect(IoLinkPlatform.isUnsupportedWindowsAclErrorCode(5), isFalse);
  });

  test('protectWindowsPrivateFile prefers native Win32 ACL, handles '
      'unsupported FS codes, and fails closed on access denied', () async {
    var icaclsCalls = 0;
    Future<ProcessResult> failIfRun(String exe, List<String> args) async {
      icaclsCalls++;
      return ProcessResult(0, 0, '', '');
    }

    // 1. Native Win32 applied -> zero icacls invocations.
    await IoLinkPlatform.protectWindowsPrivateFile(
      r'C:\Users\Administrator\AppData\Roaming\baocode\state\mesh_policy.json.tmp',
      nativeRestrict: (_) async =>
          (status: WindowsAclStatus.applied, win32Error: 0, detail: null),
      runCommand: failIfRun,
    );
    expect(icaclsCalls, 0);

    // 2. Native Win32 ERROR_INVALID_FUNCTION (1) / ERROR_NOT_SUPPORTED (50)
    // -> safe unsupported-FS fallback without spawning icacls.
    await IoLinkPlatform.protectWindowsPrivateFile(
      r'E:\mesh_policy.json.tmp',
      nativeRestrict: (_) async => (
        status: WindowsAclStatus.unsupportedFilesystem,
        win32Error: win32ErrorInvalidFunction,
        detail: 'exFAT',
      ),
      runCommand: failIfRun,
    );
    expect(icaclsCalls, 0);

    // 3. Native Win32 ERROR_ACCESS_DENIED (5) -> strict fail closed.
    await expectLater(
      IoLinkPlatform.protectWindowsPrivateFile(
        r'C:\protected\mesh_policy.json.tmp',
        nativeRestrict: (_) async => (
          status: WindowsAclStatus.accessDenied,
          win32Error: win32ErrorAccessDenied,
          detail: 'denied',
        ),
        runCommand: failIfRun,
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(icaclsCalls, 0);
  });

  test('protectWindowsPrivateFile icacls fallback recovers from Server 2019 '
      'exit=-1 on *SID or combined flags while failing closed on real '
      'denials', () async {
    const env = {
      'SystemRoot': r'C:\Windows',
      'USERDOMAIN': 'WIN-SERVER',
      'USERNAME': 'Administrator',
    };
    const unavailable = (
      status: WindowsAclStatus.unavailable,
      win32Error: 0,
      detail: 'test fallback',
    );

    // 1. *SID returns exit=-1 -> falls back to DOMAIN\USERNAME:(F) and succeeds.
    final calls1 = <List<String>>[];
    await IoLinkPlatform.protectWindowsPrivateFile(
      '/tmp/mesh_policy.json.tmp',
      nativeRestrict: (_) async => unavailable,
      resolveSid: () async => 'S-1-5-21-1000-2000-3000-500',
      environment: env,
      runCommand: (exe, args) async {
        calls1.add(args);
        if (args.contains('*S-1-5-21-1000-2000-3000-500:(F)')) {
          return ProcessResult(1, -1, '', 'invalid');
        }
        return ProcessResult(2, 0, 'processed 1 files', '');
      },
    );
    expect(calls1.length, 2);
    expect(calls1[0], contains('*S-1-5-21-1000-2000-3000-500:(F)'));
    expect(calls1[1], contains(r'WIN-SERVER\Administrator:(F)'));

    // 2. Combined `/inheritance:r /grant:r` returns exit=-1 for all
    // principals -> two-step `/grant:r` then `/inheritance:r` succeeds.
    final calls2 = <List<String>>[];
    await IoLinkPlatform.protectWindowsPrivateFile(
      '/tmp/mesh_policy2.json.tmp',
      nativeRestrict: (_) async => unavailable,
      resolveSid: () async => 'S-1-5-21-1000-2000-3000-500',
      environment: env,
      runCommand: (exe, args) async {
        calls2.add(args);
        if (args.contains('/inheritance:r') && args.contains('/grant:r')) {
          return ProcessResult(1, -1, '', '');
        }
        return ProcessResult(2, 0, 'ok', '');
      },
    );
    expect(calls2.length, 5);
    // Verify two-step grants owner BEFORE stripping inheritance.
    expect(calls2[3], contains('/grant:r'));
    expect(calls2[3], isNot(contains('/inheritance:r')));
    expect(calls2[4], contains('/inheritance:r'));
    expect(calls2[4], isNot(contains('/grant:r')));

    // 3. Explicit Access is denied stops immediately without retrying.
    final calls3 = <List<String>>[];
    await expectLater(
      IoLinkPlatform.protectWindowsPrivateFile(
        '/tmp/mesh_policy3.json.tmp',
        nativeRestrict: (_) async => unavailable,
        resolveSid: () async => 'S-1-5-21-1000-2000-3000-500',
        environment: env,
        runCommand: (exe, args) async {
          calls3.add(args);
          return ProcessResult(1, 5, '', 'Access is denied.');
        },
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(calls3.length, 1);

    // 4. All attempts fail with exit=-1 (no unsupported-FS signal) -> fail closed.
    await expectLater(
      IoLinkPlatform.protectWindowsPrivateFile(
        '/tmp/mesh_policy4.json.tmp',
        nativeRestrict: (_) async => unavailable,
        resolveSid: () async => 'S-1-5-21-1000-2000-3000-500',
        environment: env,
        runCommand: (exe, args) async => ProcessResult(1, -1, '', 'boom'),
      ),
      throwsA(isA<FileSystemException>()),
    );

    // 5. Two-step fallback where `/grant:r` succeeds but `/inheritance:r`
    // fails (even with an unsupported-looking string) must fail closed because
    // inherited ACEs remain attached to an ACL-capable volume.
    await expectLater(
      IoLinkPlatform.protectWindowsPrivateFile(
        '/tmp/mesh_policy5.json.tmp',
        nativeRestrict: (_) async => unavailable,
        resolveSid: () async => 'S-1-5-21-1000-2000-3000-500',
        environment: env,
        runCommand: (exe, args) async {
          if (args.contains('/inheritance:r') && args.contains('/grant:r')) {
            return ProcessResult(1, -1, '', '');
          }
          if (args.contains('/grant:r')) {
            return ProcessResult(2, 0, 'ok', '');
          }
          return ProcessResult(3, 50, '', 'The request is not supported.');
        },
      ),
      throwsA(isA<FileSystemException>()),
    );

    // 6. Exception thrown by nativeRestrict (e.g. process isolate error) falls
    // through cleanly to icacls fallback.
    var fallbackRan = false;
    await IoLinkPlatform.protectWindowsPrivateFile(
      '/tmp/mesh_policy6.json.tmp',
      nativeRestrict: (_) async => throw StateError('isolate gone'),
      resolveSid: () async => 'S-1-5-21-1000-2000-3000-500',
      environment: env,
      runCommand: (exe, args) async {
        fallbackRan = true;
        return ProcessResult(1, 0, 'ok', '');
      },
    );
    expect(fallbackRan, isTrue);
  });

  test('resolveProbeUri normalizes relay /ping without double slashes', () {
    expect(
      IoLinkPlatform.resolveProbeUri('https://relay.example.com')?.toString(),
      'https://relay.example.com/ping',
    );
    expect(
      IoLinkPlatform.resolveProbeUri('https://relay.example.com/')?.toString(),
      'https://relay.example.com/ping',
    );
    expect(
      IoLinkPlatform.resolveProbeUri('https://relay.example.com/custom/')
          ?.toString(),
      'https://relay.example.com/ping',
    );
    expect(IoLinkPlatform.resolveProbeUri('not-a-url'), isNull);
  });

  test('probeRelay sends Basic proxy credentials on 407 challenge', () async {
    final seenAuth = <String>[];
    final proxyServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => proxyServer.close(force: true));
    proxyServer.listen((req) {
      final auth = req.headers.value(HttpHeaders.proxyAuthorizationHeader);
      if (auth == null) {
        req.response.statusCode = HttpStatus.proxyAuthenticationRequired;
        req.response.headers.set(
          HttpHeaders.proxyAuthenticateHeader,
          'Basic realm="test"',
        );
      } else {
        seenAuth.add(auth);
        req.response.statusCode = req.uri.path == '/ping' ? 200 : 404;
      }
      req.response.close();
    });

    final proxy = NetworkProxy(
      system: () async => ProxyRoute.manual(
        ProxyServer(
          '127.0.0.1',
          proxyServer.port,
          username: 'alice',
          password: 'secret',
        ),
      ),
      environment: () async => const {},
    );
    await proxy.resolve();
    final platform = IoLinkPlatform(proxy: proxy);
    await HttpOverrides.runWithHttpOverrides(() async {
      expect(await platform.probeRelay('http://relay.invalid/'), isTrue);
    }, _RealHttpOverrides());
    final expected = 'Basic ${base64Encode(utf8.encode('alice:secret'))}';
    expect(seenAuth, [expected]);
  });

  test(
    'probeRelay honors proxy bypass consistently with relay URL resolution',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) {
        req.response.statusCode = req.uri.path == '/ping' ? 200 : 404;
        req.response.close();
      });

      // Configure a dead proxy: loopback must still bypass it and succeed.
      final proxy = NetworkProxy(
        system: () async =>
            ProxyRoute.manual(const ProxyServer('127.0.0.1', 1)),
        environment: () async => const {},
      );
      await proxy.resolve();
      final platform = IoLinkPlatform(proxy: proxy);
      await HttpOverrides.runWithHttpOverrides(() async {
        expect(
          await platform.probeRelay('http://127.0.0.1:${server.port}'),
          isTrue,
        );
      }, _RealHttpOverrides());
    },
  );
}

class _RealHttpOverrides extends HttpOverrides {}
