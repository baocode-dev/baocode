import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/notifications/webhook_security.dart';
import 'package:baocode/notifications/webhook_transport.dart';
import 'package:baocode/notifications/webhook_transport_io.dart'
    hide classifyTransportError;
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('WebhookSecurity.validateWebhookUri', () {
    test('accepts public HTTPS URLs by default', () {
      final uri = WebhookSecurity.validateWebhookUri(
        'https://ntfy.sh/my-topic',
        allowPrivateNetwork: false,
      );
      expect(uri.scheme, 'https');
      expect(uri.host, 'ntfy.sh');
      expect(WebhookSecurity.safeOrigin(uri), 'https://ntfy.sh');
    });

    test('rejects non-http(s) schemes and embedded credentials', () {
      for (final bad in [
        '',
        '   ',
        'file:///etc/passwd',
        'ftp://example.com/hook',
        'data:text/plain,hello',
        'gopher://example.com/1',
        'https://user:pass@example.com/hook',
        'https://token@example.com/hook',
        'https://example.com/hook with spaces',
        'not-a-url',
      ]) {
        expect(
          () => WebhookSecurity.validateWebhookUri(
            bad,
            allowPrivateNetwork: false,
          ),
          throwsA(isA<WebhookValidationException>()),
          reason: 'Expected rejection for "$bad"',
        );
      }
    });

    test('rejects control characters (CR/LF/NUL) in URLs and tokens', () {
      for (final bad in [
        'https://example.com/hook\r\nX-Injected: 1',
        'https://example.com/hook\n',
        'https://example.com/hook\x00',
        'https://example.com/\x07bell',
      ]) {
        expect(
          () => WebhookSecurity.validateWebhookUri(
            bad,
            allowPrivateNetwork: false,
          ),
          throwsA(
            isA<WebhookValidationException>().having(
              (e) => e.error,
              'error',
              WebhookUrlError.controlCharacters,
            ),
          ),
          reason: 'Expected controlCharacters rejection for "$bad"',
        );
      }

      for (final badToken in [
        'abc\r\nInjected: yes',
        'abc\ndef',
        'abc\x00def',
        '令牌-non-ascii',
      ]) {
        expect(
          () => WebhookSecurity.validateToken(badToken),
          throwsA(isA<WebhookValidationException>()),
          reason: 'Expected token rejection for "$badToken"',
        );
      }
      expect(WebhookSecurity.validateToken('   '), isNull);
      expect(WebhookSecurity.validateToken('tok_123'), 'tok_123');
    });

    test('requires HTTPS by default and for public IPs even with LAN on', () {
      expect(
        () => WebhookSecurity.validateWebhookUri(
          'http://ntfy.sh/topic',
          allowPrivateNetwork: false,
        ),
        throwsA(
          isA<WebhookValidationException>().having(
            (e) => e.error,
            'error',
            WebhookUrlError.httpsRequired,
          ),
        ),
      );
      expect(
        () => WebhookSecurity.validateWebhookUri(
          'http://93.184.216.34/hook',
          allowPrivateNetwork: true,
        ),
        throwsA(
          isA<WebhookValidationException>().having(
            (e) => e.error,
            'error',
            WebhookUrlError.httpsRequired,
          ),
        ),
      );
    });

    test('permanently blocks loopback, IMDS, link-local, multicast, reserved '
        'even when allowPrivateNetwork is true', () {
      const permanentBlocked = [
        'https://127.0.0.1/hook',
        'http://127.0.0.1:8080/hook',
        'https://127.255.255.254/hook',
        'https://[::1]/hook',
        'https://localhost/hook',
        'https://LOCALHOST./hook',
        'https://foo.localhost/hook',
        'https://169.254.169.254/latest/meta-data',
        'https://169.254.0.1/hook',
        'https://[fe80::1]/hook',
        'https://[fe80::1%25en0]/hook',
        'https://100.100.100.200/latest/meta-data',
        'https://metadata.google.internal/computeMetadata/v1/',
        'https://metadata.goog/computeMetadata/v1/',
        'https://0.0.0.0/hook',
        'https://[::]/hook',
        'https://224.0.0.1/hook',
        'https://240.0.0.1/hook',
        'https://255.255.255.255/hook',
        'https://[ff02::1]/hook',
        // IPv4-mapped IPv6 bypass attempts
        'https://[::ffff:127.0.0.1]/hook',
        'https://[::ffff:7f00:1]/hook',
        'https://[::ffff:169.254.169.254]/hook',
        'https://[::ffff:100.100.100.200]/hook',
        'https://[0:0:0:0:0:ffff:127.0.0.1]/hook',
        // Deprecated IPv4-compatible / NAT64 / 6to4 embedded loopback/IMDS
        'https://[::127.0.0.1]/hook',
        'https://[64:ff9b::169.254.169.254]/hook',
        'https://[2002:7f00:0001::]/hook',
        // Non-canonical numeric IPv4 bypass attempts
        'https://2130706433/hook',
        'https://0x7f000001/hook',
        'https://0177.0.0.1/hook',
        'https://127.1/hook',
      ];
      // IPv4/IPv6 documentation, transition, discard, site-local, local NAT64
      const extraBlocked = [
        'https://[2001::1]/hook',
        'https://[::ffff:0:0:1]/hook',
        'https://[64:ff9b:1::1]/hook',
        'https://[fec0::1]/hook',
        'https://[100::1]/hook',
        'https://[2001:db8::1]/hook',
        'https://[3fff::1]/hook',
        'https://192.0.2.1/hook',
        'https://198.51.100.1/hook',
        'https://203.0.113.1/hook',
      ];
      for (final allowLan in [false, true]) {
        for (final url in permanentBlocked.followedBy(extraBlocked)) {
          expect(
            () => WebhookSecurity.validateWebhookUri(
              url,
              allowPrivateNetwork: allowLan,
            ),
            throwsA(isA<WebhookValidationException>()),
            reason: 'Expected block for "$url" (allowLan=$allowLan)',
          );
        }
      }

      // 198.18.0.0/15 is intentionally NOT blocked (Clash/Surge/Mihomo
      // default fake-ip pool).
      expect(
        WebhookSecurity.validateWebhookUri(
          'https://198.18.0.1/hook',
          allowPrivateNetwork: false,
        ),
        isA<Uri>(),
      );
    });

    test(
      'rejects invalid ports and preserves non-default port in safeOrigin',
      () {
        for (final bad in [
          'https://example.com:0/hook',
          'https://example.com:65536/hook',
          'https://example.com:99999/hook',
        ]) {
          expect(
            () => WebhookSecurity.validateWebhookUri(
              bad,
              allowPrivateNetwork: false,
            ),
            throwsA(isA<WebhookValidationException>()),
            reason: 'Expected port rejection for "$bad"',
          );
        }
        expect(
          WebhookSecurity.safeOrigin(
            Uri.parse('https://example.com:8443/secret'),
          ),
          'https://example.com:8443',
        );
        expect(
          WebhookSecurity.safeOrigin(
            Uri.parse('https://example.com:443/secret'),
          ),
          'https://example.com',
        );
        expect(
          WebhookSecurity.safeOrigin(Uri.parse('http://10.0.0.1:8080/secret')),
          'http://10.0.0.1:8080',
        );
      },
    );

    test('blocks private networks by default and allows them only when '
        'allowPrivateNetwork is enabled', () {
      const privateUrls = [
        'https://10.0.0.5/hook',
        'http://10.0.0.5:8080/hook',
        'https://172.16.1.2/hook',
        'http://172.31.255.10/hook',
        'https://192.168.1.20/hook',
        'http://192.168.1.20:8080/hook',
        'https://100.64.0.1/hook',
        'http://100.127.255.254/hook',
        'https://[fc00::1]/hook',
        'http://[fd12:3456::1]:8080/hook',
        'https://[::ffff:10.0.0.1]/hook',
        'http://[::ffff:192.168.1.5]/hook',
      ];
      for (final url in privateUrls) {
        expect(
          () => WebhookSecurity.validateWebhookUri(
            url,
            allowPrivateNetwork: false,
          ),
          throwsA(isA<WebhookValidationException>()),
          reason: 'Expected default block for "$url"',
        );
        expect(
          WebhookSecurity.validateWebhookUri(url, allowPrivateNetwork: true),
          isA<Uri>(),
          reason: 'Expected allowPrivateNetwork=true allow for "$url"',
        );
      }

      // .local and .internal blocked by default
      for (final hostUrl in [
        'https://ntfy.local/topic',
        'https://gotify.internal/message',
      ]) {
        expect(
          () => WebhookSecurity.validateWebhookUri(
            hostUrl,
            allowPrivateNetwork: false,
          ),
          throwsA(
            isA<WebhookValidationException>().having(
              (e) => e.error,
              'error',
              WebhookUrlError.privateNetworkBlocked,
            ),
          ),
        );
        // Allowed statically when LAN enabled (DNS check enforces resolved IPs)
        expect(
          WebhookSecurity.validateWebhookUri(
            hostUrl,
            allowPrivateNetwork: true,
          ),
          isA<Uri>(),
        );
      }
    });
  });

  group('DNS resolution enforcement and transport hardening', () {
    test('validateResolvedAddresses rejects private, loopback, IMDS, empty, '
        'and mixed public+HTTP', () {
      final httpsUri = Uri.parse('https://ntfy.example.com/topic');
      final httpUri = Uri.parse('http://ntfy.home.local/topic');

      expect(
        () => WebhookSecurity.validateResolvedAddresses(
          httpsUri,
          const [],
          allowPrivateNetwork: true,
        ),
        throwsA(isA<WebhookValidationException>()),
      );
      expect(
        () => WebhookSecurity.validateResolvedAddresses(httpsUri, const [
          '93.184.216.34',
          '10.0.0.2',
        ], allowPrivateNetwork: false),
        throwsA(
          isA<WebhookValidationException>().having(
            (e) => e.error,
            'error',
            WebhookUrlError.privateNetworkBlocked,
          ),
        ),
      );
      expect(
        () => WebhookSecurity.validateResolvedAddresses(httpsUri, const [
          '10.0.0.2',
          '127.0.0.1',
        ], allowPrivateNetwork: true),
        throwsA(
          isA<WebhookValidationException>().having(
            (e) => e.error,
            'error',
            WebhookUrlError.loopbackBlocked,
          ),
        ),
      );
      expect(
        () => WebhookSecurity.validateResolvedAddresses(httpsUri, const [
          '::ffff:169.254.169.254',
        ], allowPrivateNetwork: true),
        throwsA(
          isA<WebhookValidationException>().having(
            (e) => e.error,
            'error',
            WebhookUrlError.linkLocalOrMetadataBlocked,
          ),
        ),
      );
      // HTTP allowed ONLY when ALL resolved addresses are private
      expect(
        () => WebhookSecurity.validateResolvedAddresses(httpUri, const [
          '192.168.1.50',
          '10.0.0.10',
        ], allowPrivateNetwork: true),
        returnsNormally,
      );
      expect(
        () => WebhookSecurity.validateResolvedAddresses(httpUri, const [
          '192.168.1.50',
          '93.184.216.34',
        ], allowPrivateNetwork: true),
        throwsA(
          isA<WebhookValidationException>().having(
            (e) => e.error,
            'error',
            WebhookUrlError.httpsRequired,
          ),
        ),
      );
    });

    test('IoWebhookTransport blocks DNS lookup returning loopback/private '
        'before creating any HTTP client', () async {
      var clientCreated = false;
      final transport = IoWebhookTransport(
        lookup: (_) async => [InternetAddress('127.0.0.1')],
        findProxy: (_) => 'DIRECT',
        clientFactory: (_) {
          clientCreated = true;
          return HttpClient();
        },
      );
      await expectLater(
        transport.post(
          WebhookRequest(
            uri: Uri.parse('https://rebind.example.com/hook'),
            headers: const {'Content-Type': 'application/json'},
            body: '{}',
            allowPrivateNetwork: true,
          ),
        ),
        throwsA(
          isA<WebhookValidationException>().having(
            (e) => e.error,
            'error',
            WebhookUrlError.loopbackBlocked,
          ),
        ),
      );
      expect(clientCreated, isFalse);

      final privateTransport = IoWebhookTransport(
        lookup: (_) async => [InternetAddress('10.20.30.40')],
        findProxy: (_) => 'DIRECT',
        clientFactory: (_) {
          clientCreated = true;
          return HttpClient();
        },
      );
      await expectLater(
        privateTransport.post(
          WebhookRequest(
            uri: Uri.parse('https://internal.example.com/hook'),
            headers: const {'Content-Type': 'application/json'},
            body: '{}',
            allowPrivateNetwork: false,
          ),
        ),
        throwsA(
          isA<WebhookValidationException>().having(
            (e) => e.error,
            'error',
            WebhookUrlError.privateNetworkBlocked,
          ),
        ),
      );
      expect(clientCreated, isFalse);
    });

    test(
      'IoWebhookTransport pins direct connections and blocks 3xx redirects',
      () async {
        bool? sawFollowRedirects;
        int? sawMaxRedirects;
        final bodyBytes = <int>[];
        Future<ConnectionTask<Socket>> Function(Uri, String?, int?)?
        capturedFactory;

        final transport = IoWebhookTransport(
          lookup: (_) async => [InternetAddress('192.168.10.20')],
          findProxy: (_) => 'DIRECT',
          clientFactory: (_) => _FakeHttpClient(
            statusCode: HttpStatus.found,
            onConnectionFactory: (f) => capturedFactory = f,
            onFollowRedirects: (follow) => sawFollowRedirects = follow,
            onMaxRedirects: (max) => sawMaxRedirects = max,
            onBody: bodyBytes.addAll,
          ),
        );

        final response = await transport.post(
          WebhookRequest(
            uri: Uri.parse('http://ntfy.home.local/topic'),
            headers: const {'Content-Type': 'text/plain; charset=utf-8'},
            body: 'ping',
            allowPrivateNetwork: true,
          ),
        );
        expect(capturedFactory, isNotNull);
        expect(utf8.decode(bodyBytes), 'ping');
        expect(sawFollowRedirects, isFalse);
        expect(sawMaxRedirects, 0);
        expect(response.statusCode, HttpStatus.found);
        expect(response.redirected, isTrue);
        expect(response.isSuccess, isFalse);

        // Pinned factory rejects unexpected host or proxy hop.
        await expectLater(
          capturedFactory!(
            Uri.parse('http://evil.example.com/topic'),
            null,
            null,
          ),
          throwsA(isA<WebhookValidationException>()),
        );
        await expectLater(
          capturedFactory!(
            Uri.parse('http://ntfy.home.local/topic'),
            'proxy.local',
            8080,
          ),
          throwsA(isA<WebhookValidationException>()),
        );
      },
    );

    test(
      'proxy path enforces DNS SSRF, blocks plaintext public HTTP downgrade, '
      'fails closed on DNS error, and mounts SecurityContext',
      () async {
        var clientCreated = false;
        final loopbackProxy = IoWebhookTransport(
          lookup: (_) async => [InternetAddress('127.0.0.1')],
          findProxy: (_) => 'PROXY proxy.corp:8080',
          clientFactory: (_) {
            clientCreated = true;
            return HttpClient();
          },
        );
        await expectLater(
          loopbackProxy.post(
            WebhookRequest(
              uri: Uri.parse('https://evil.example.com/hook'),
              headers: const {'Content-Type': 'application/json'},
              body: '{}',
              allowPrivateNetwork: true,
            ),
          ),
          throwsA(
            isA<WebhookValidationException>().having(
              (e) => e.error,
              'error',
              WebhookUrlError.loopbackBlocked,
            ),
          ),
        );
        expect(clientCreated, isFalse);

        final failedDnsProxy = IoWebhookTransport(
          lookup: (_) => Future.error(const SocketException('nxdomain')),
          findProxy: (_) => 'PROXY proxy.corp:8080',
          clientFactory: (_) {
            clientCreated = true;
            return HttpClient();
          },
        );
        await expectLater(
          failedDnsProxy.post(
            WebhookRequest(
              uri: Uri.parse('https://unknown.example.com/hook'),
              headers: const {'Content-Type': 'application/json'},
              body: '{}',
              allowPrivateNetwork: true,
            ),
          ),
          throwsA(isA<WebhookValidationException>()),
        );
        expect(clientCreated, isFalse);

        final downgradeProxy = IoWebhookTransport(
          lookup: (_) async => [InternetAddress('93.184.216.34')],
          findProxy: (_) => 'PROXY proxy.corp:8080',
          clientFactory: (_) {
            clientCreated = true;
            return HttpClient();
          },
        );
        await expectLater(
          downgradeProxy.post(
            WebhookRequest(
              uri: Uri.parse('http://public.example.com/hook'),
              headers: const {'Content-Type': 'application/json'},
              body: '{}',
              allowPrivateNetwork: true,
            ),
          ),
          throwsA(
            isA<WebhookValidationException>().having(
              (e) => e.error,
              'error',
              WebhookUrlError.httpsRequired,
            ),
          ),
        );
        expect(clientCreated, isFalse);

        SecurityContext? receivedContext;
        final expectedContext = SecurityContext(withTrustedRoots: false);
        final okProxy = IoWebhookTransport(
          lookup: (_) async => [InternetAddress('93.184.216.34')],
          findProxy: (_) => 'PROXY proxy.corp:8080; DIRECT',
          securityContext: () async => expectedContext,
          clientFactory: (ctx) {
            receivedContext = ctx;
            return _FakeHttpClient(
              statusCode: HttpStatus.ok,
              onConnectionFactory: (_) {},
              onFollowRedirects: (_) {},
              onMaxRedirects: (_) {},
              onBody: (_) {},
            );
          },
        );
        final res = await okProxy.post(
          WebhookRequest(
            uri: Uri.parse('https://public.example.com/hook'),
            headers: const {'Content-Type': 'application/json'},
            body: '{}',
            allowPrivateNetwork: false,
          ),
        );
        expect(res.isSuccess, isTrue);
        expect(receivedContext, same(expectedContext));
      },
    );

    test(
      'private LAN targets bypass proxy and force pinned direct connection',
      () async {
        Future<ConnectionTask<Socket>> Function(Uri, String?, int?)?
        capturedFactory;
        String? capturedProxy;
        final transport = IoWebhookTransport(
          lookup: (_) async => [InternetAddress('192.168.1.50')],
          findProxy: (_) => 'PROXY proxy.corp:8080',
          clientFactory: (_) => _SpyProxyHttpClient(
            statusCode: HttpStatus.ok,
            onConnectionFactory: (f) => capturedFactory = f,
            onFindProxy: (f) =>
                capturedProxy = f(Uri.parse('http://ntfy.home.local')),
          ),
        );
        final res = await transport.post(
          WebhookRequest(
            uri: Uri.parse('http://ntfy.home.local/topic'),
            headers: const {'Content-Type': 'text/plain; charset=utf-8'},
            body: 'hi',
            allowPrivateNetwork: true,
          ),
        );
        expect(res.isSuccess, isTrue);
        expect(capturedFactory, isNotNull);
        expect(capturedProxy, 'DIRECT');
      },
    );

    test('drainResponseCapped completes cleanly with TimeoutException when '
        'aborted during stalled body', () async {
      final controller = StreamController<List<int>>();
      addTearDown(controller.close);
      void Function(Object error)? abortFn;
      final drainFuture = drainResponseCapped(
        controller.stream,
        onRegisterAbort: (fn) => abortFn = fn,
      );
      expect(abortFn, isNotNull);
      abortFn!(TimeoutException('aborted'));
      await expectLater(drainFuture, throwsA(isA<TimeoutException>()));
    });

    test('awaitSocketWithTimeout cancels and destroys late-arriving socket', () async {
      var cancelled = false;
      var destroyed = false;
      final lateSocketCompleter = Completer<Socket>();
      final future = awaitSocketWithTimeout<Socket>(
        lateSocketCompleter.future,
        timeout: const Duration(milliseconds: 20),
        isCancelled: () => false,
        onCancel: () => cancelled = true,
        onLateSocket: (_) => destroyed = true,
      );
      await expectLater(future, throwsA(isA<TimeoutException>()));
      expect(cancelled, isTrue);
      // Complete late socket after timeout: must call onLateSocket to destroy.
      lateSocketCompleter.complete(_DummySocket());
      await Future<void>.delayed(Duration.zero);
      expect(destroyed, isTrue);
    });

    test('awaitSocketWithTimeout fails immediately on pending cancellation and '
        'swallows cleanup callback errors', () async {
      var cancelFlag = false;
      var destroyed = false;
      final socketCompleter = Completer<Socket>();
      final future = awaitSocketWithTimeout<Socket>(
        socketCompleter.future,
        timeout: const Duration(seconds: 5),
        isCancelled: () => cancelFlag,
        onCancel: () => throw StateError('cancel error'),
        onLateSocket: (_) {
          destroyed = true;
          throw StateError('destroy error');
        },
      );
      cancelFlag = true;
      socketCompleter.complete(_DummySocket());
      // Must fail immediately (well before 5s timer) without unhandled errors.
      await expectLater(future, throwsA(isA<SocketException>()));
      expect(destroyed, isTrue);

      // Already-cancelled entry completes immediately and cleans up late socket.
      var alreadyDestroyed = false;
      final alreadyLate = Completer<Socket>();
      await expectLater(
        awaitSocketWithTimeout<Socket>(
          alreadyLate.future,
          timeout: const Duration(seconds: 5),
          isCancelled: () => true,
          onCancel: () => throw StateError('cancel error'),
          onLateSocket: (_) => alreadyDestroyed = true,
        ),
        throwsA(isA<SocketException>()),
      );
      alreadyLate.complete(_DummySocket());
      await Future<void>.delayed(Duration.zero);
      expect(alreadyDestroyed, isTrue);
    });

    test('classifyTransportError uses real SDK types without leaking URLs', () {
      expect(
        classifyTransportError(
          const HttpException('failed https://secret.example/path?k=v'),
        ),
        'http_error',
      );
      expect(
        classifyTransportError(const HandshakeException('cert failed')),
        'tls_error',
      );
      expect(
        classifyTransportError(const SocketException('refused')),
        'network_error',
      );
      expect(classifyTransportError(TimeoutException('slow')), 'timeout');
    });

    test('timeout actively aborts request and force-closes client without late '
        'delivery', () async {
      var aborted = false;
      var closedForce = false;
      final hang = Completer<HttpClientResponse>();
      final transport = IoWebhookTransport(
        lookup: (_) async => [InternetAddress('93.184.216.34')],
        findProxy: (_) => 'DIRECT',
        securityContext: () async => SecurityContext(withTrustedRoots: false),
        clientFactory: (_) => _HangingHttpClient(
          responseFuture: hang.future,
          onAbort: () => aborted = true,
          onClose: ({required bool force}) => closedForce = force,
        ),
      );
      await expectLater(
        transport.post(
          WebhookRequest(
            uri: Uri.parse('https://slow.example.com/hook'),
            headers: const {'Content-Type': 'application/json'},
            body: '{}',
            allowPrivateNetwork: false,
            totalTimeout: const Duration(milliseconds: 50),
          ),
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(aborted, isTrue);
      expect(closedForce, isTrue);
    });

    test('stripDirectProxyFallback removes DIRECT fallback entries', () {
      expect(
        stripDirectProxyFallback('PROXY 127.0.0.1:7890; DIRECT'),
        'PROXY 127.0.0.1:7890',
      );
      expect(stripDirectProxyFallback('DIRECT'), '');
      expect(
        stripDirectProxyFallback('PROXY a:1; SOCKS5 b:2; direct'),
        'PROXY a:1; SOCKS5 b:2',
      );
    });

    test('drainResponseCapped cancels stream past 4 KB', () async {
      var cancelled = false;
      final controller = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      final future = drainResponseCapped(controller.stream, maxBytes: 4096);
      controller.add(Uint8List(2048));
      controller.add(Uint8List(2048));
      controller.add(Uint8List(1024));
      final truncated = await future;
      expect(truncated, isTrue);
      expect(cancelled, isTrue);

      final small = await drainResponseCapped(
        Stream.value(Uint8List(512)),
        maxBytes: 4096,
      );
      expect(small, isFalse);
    });
  });

  group('Redaction, header encoding, and safe project names', () {
    test('redacts common secret patterns and truncates titles to 80 chars', () {
      // Build synthetic secret-shaped fixtures at runtime so static secret
      // scanners never flag test literals while testing the exact patterns.
      final skToken = ['sk', 'abc1234567890'].join('-');
      final ghpToken = ['ghp', '1234567890abcd'].join('_');
      final ghoToken = ['gho', '0987654321abcd'].join('_');
      final googleKey = ['AIza', 'SyD123456789012'].join();
      final awsKey = ['AKIA', 'IOSFODNN7EXAMPLE'].join();
      final awsTempKey = ['ASIA', 'IOSFODNN7EXAMPLE'].join();
      final bearerToken = ['Bearer', 'my.secret.token'].join(' ');
      final slackToken = ['xoxb', '123456789012', 'abc'].join('-');
      final ntfyToken = ['tk', 'abcdef123456789'].join('_');
      final serverChanKey = ['SCT', '987654SECRET'].join();
      final jwtToken = [
        'eyJhbGciOiJIUzI1NiJ9',
        'eyJzdWIiOiIxMjM0NTY3ODkwIn0',
        ['dozjgNryP4J3jVmNHl0w5N', 'XgL0n3I9PlFUP0THsR8U'].join('_'),
      ].join('.');
      final raw = [
        'Fix',
        skToken,
        ghpToken,
        ghoToken,
        googleKey,
        awsKey,
        awsTempKey,
        bearerToken,
        slackToken,
        ntfyToken,
        serverChanKey,
        jwtToken,
        'https://hooks.example.com/secret/path?token=xyz',
      ].join(' ');
      final redacted = WebhookSecurity.redactSecrets(raw);
      expect(redacted, isNot(contains(skToken.substring(0, 6))));
      expect(redacted, isNot(contains(ghpToken.substring(0, 7))));
      expect(redacted, isNot(contains(ghoToken.substring(0, 7))));
      expect(redacted, isNot(contains(googleKey.substring(0, 7))));
      expect(redacted, isNot(contains(awsKey.substring(0, 7))));
      expect(redacted, isNot(contains(awsTempKey.substring(0, 7))));
      expect(redacted, isNot(contains('my.secret.token')));
      expect(redacted, isNot(contains(slackToken.substring(0, 8))));
      expect(redacted, isNot(contains(ntfyToken.substring(0, 9))));
      expect(redacted, isNot(contains(serverChanKey.substring(0, 9))));
      expect(redacted, isNot(contains(jwtToken.substring(0, 8))));
      expect(redacted, isNot(contains('/secret/path')));
      expect(redacted, contains('https://hooks.example.com'));
      expect(redacted, contains('Bearer [REDACTED]'));

      final titleSecret = ['sk', 'shouldredact12345'].join('-');
      final longTitle = '${'a' * 120} $titleSecret';
      final sanitized = WebhookSecurity.sanitizeTitle(longTitle);
      expect(sanitized.length, lessThanOrEqualTo(80));
      expect(sanitized, isNot(contains(titleSecret.substring(0, 15))));

      // UTF-16 surrogate pair safety: emoji at truncation boundary must not
      // produce a lone high surrogate.
      final emojiTitle = '${'a' * 78}😀tail';
      final safeEmoji = WebhookSecurity.sanitizeTitle(emojiTitle);
      expect(safeEmoji.length, lessThanOrEqualTo(80));
      for (var i = 0; i < safeEmoji.length; i++) {
        final unit = safeEmoji.codeUnitAt(i);
        if (unit >= 0xD800 && unit <= 0xDBFF) {
          expect(i + 1, lessThan(safeEmoji.length));
          final next = safeEmoji.codeUnitAt(i + 1);
          expect(next, inInclusiveRange(0xDC00, 0xDFFF));
          i++;
        }
      }

      expect(
        WebhookSecurity.safeErrorCategory(
          const SocketException('proxy user:pass@10.0.0.1 failed'),
        ),
        'network_error',
      );
      expect(
        WebhookSecurity.safeErrorCategory(TimeoutException('secret url')),
        'timeout',
      );
    });

    test('sanitizeLogMessage strips secret URLs, queries, and tokens', () {
      final sendKey = ['SCT', '12345SECRET'].join();
      final url = 'https://sctapi.ftqq.com/$sendKey.send?foo=bar';
      final token = ['tk', 'super_secret_987654'].join('_');
      final msg = WebhookSecurity.sanitizeLogMessage(
        'POST $url failed with $token and https://other.example/path?k=v',
        secretUrl: url,
        secretToken: token,
      );
      expect(msg, isNot(contains(sendKey)));
      expect(msg, isNot(contains('foo=bar')));
      expect(msg, isNot(contains(token)));
      expect(msg, isNot(contains('/path?k=v')));
      expect(msg, contains('https://sctapi.ftqq.com'));
      expect(msg, contains('https://other.example'));
    });

    test('encodeNtfyTitle uses RFC 2047 UTF-8 Base64 for non-ASCII and strips '
        'control characters', () {
      final ascii = WebhookSecurity.encodeNtfyTitle('BaoCode\r\nDone');
      expect(ascii, 'BaoCode Done');
      expect(ascii, isNot(contains('\r')));
      expect(ascii, isNot(contains('\n')));

      final longAscii = WebhookSecurity.encodeNtfyTitle('A' * 120);
      expect(longAscii.length, lessThanOrEqualTo(80));
      expect(longAscii, endsWith('...'));

      final zh = WebhookSecurity.encodeNtfyTitle('BaoCode · 任务已完成\r\n注入');
      expect(zh, startsWith('=?UTF-8?B?'));
      expect(zh, endsWith('?='));
      expect(RegExp(r'^[\x20-\x7E]+$').hasMatch(zh), isTrue);
      final b64 = zh.substring('=?UTF-8?B?'.length, zh.length - 2);
      expect(utf8.decode(base64.decode(b64)), contains('任务已完成'));
    });

    test('safeProjectName returns only directory basename', () {
      expect(
        WebhookSecurity.safeProjectName('/Users/alice/work/baocode/'),
        'baocode',
      );
      expect(
        WebhookSecurity.safeProjectName(r'C:\Users\alice\repo\app'),
        'app',
      );
      expect(WebhookSecurity.safeProjectName(''), '');
      expect(WebhookSecurity.safeProjectName(null), '');
    });
  });
}

class _FakeHttpClient implements HttpClient {
  _FakeHttpClient({
    required this.statusCode,
    required this.onConnectionFactory,
    required this.onFollowRedirects,
    required this.onMaxRedirects,
    required this.onBody,
  });

  final int statusCode;
  final void Function(
    Future<ConnectionTask<Socket>> Function(Uri, String?, int?)?,
  )
  onConnectionFactory;
  final void Function(bool) onFollowRedirects;
  final void Function(int) onMaxRedirects;
  final void Function(List<int>) onBody;

  @override
  Duration? connectionTimeout;

  @override
  set findProxy(String Function(Uri url)? f) {}

  @override
  set connectionFactory(
    Future<ConnectionTask<Socket>> Function(Uri, String?, int?)? f,
  ) => onConnectionFactory(f);

  @override
  Future<HttpClientRequest> postUrl(Uri url) async => _FakeHttpClientRequest(
    statusCode: statusCode,
    onFollowRedirects: onFollowRedirects,
    onMaxRedirects: onMaxRedirects,
    onBody: onBody,
  );

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientRequest implements HttpClientRequest {
  _FakeHttpClientRequest({
    required this.statusCode,
    required this.onFollowRedirects,
    required this.onMaxRedirects,
    required this.onBody,
  });

  final int statusCode;
  final void Function(bool) onFollowRedirects;
  final void Function(int) onMaxRedirects;
  final void Function(List<int>) onBody;

  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  @override
  set followRedirects(bool value) => onFollowRedirects(value);

  @override
  set maxRedirects(int value) => onMaxRedirects(value);

  @override
  set contentLength(int value) {}

  @override
  void add(List<int> data) => onBody(data);

  @override
  Future<HttpClientResponse> close() async =>
      _FakeHttpClientResponse(statusCode);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FakeHttpClientResponse(this.statusCode);

  @override
  final int statusCode;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => const Stream<List<int>>.empty().listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, List<String>> _values = {};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = ['$value'];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HangingHttpClient implements HttpClient {
  _HangingHttpClient({
    required this.responseFuture,
    required this.onAbort,
    required this.onClose,
  });

  final Future<HttpClientResponse> responseFuture;
  final void Function() onAbort;
  final void Function({required bool force}) onClose;

  @override
  Duration? connectionTimeout;

  @override
  set findProxy(String Function(Uri url)? f) {}

  @override
  set connectionFactory(
    Future<ConnectionTask<Socket>> Function(Uri, String?, int?)? f,
  ) {}

  @override
  Future<HttpClientRequest> postUrl(Uri url) async =>
      _HangingRequest(responseFuture: responseFuture, onAbort: onAbort);

  @override
  void close({bool force = false}) => onClose(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HangingRequest implements HttpClientRequest {
  _HangingRequest({required this.responseFuture, required this.onAbort});

  final Future<HttpClientResponse> responseFuture;
  final void Function() onAbort;

  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  @override
  set followRedirects(bool value) {}

  @override
  set maxRedirects(int value) {}

  @override
  set contentLength(int value) {}

  @override
  void add(List<int> data) {}

  @override
  Future<HttpClientResponse> close() => responseFuture;

  @override
  void abort([Object? exception, StackTrace? stackTrace]) => onAbort();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SpyProxyHttpClient implements HttpClient {
  _SpyProxyHttpClient({
    required this.statusCode,
    required this.onConnectionFactory,
    required this.onFindProxy,
  });

  final int statusCode;
  final void Function(
    Future<ConnectionTask<Socket>> Function(Uri, String?, int?)?,
  )
  onConnectionFactory;
  final void Function(String Function(Uri url)) onFindProxy;

  @override
  Duration? connectionTimeout;

  @override
  set findProxy(String Function(Uri url)? f) {
    if (f != null) onFindProxy(f);
  }

  @override
  set connectionFactory(
    Future<ConnectionTask<Socket>> Function(Uri, String?, int?)? f,
  ) => onConnectionFactory(f);

  @override
  Future<HttpClientRequest> postUrl(Uri url) async => _FakeHttpClientRequest(
    statusCode: statusCode,
    onFollowRedirects: (_) {},
    onMaxRedirects: (_) {},
    onBody: (_) {},
  );

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DummySocket implements Socket {
  @override
  void destroy() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
