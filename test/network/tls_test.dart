import 'dart:io';

import 'package:baocode/network/tls.dart';
import 'package:flutter_test/flutter_test.dart';

/// A CA of the test's own, and a server's certificate (for localhost and
/// 127.0.0.1) it signed: as an upstream's whose CA the machine trusts and
/// Mozilla does not. Fixtures, for tests only.
const _ca = 'test/network/fixtures/ca.pem';
const _certificate = 'test/network/fixtures/server.pem';
const _key = 'test/network/fixtures/server.key';

Future<HttpServer> _serve() async {
  final server = await HttpServer.bindSecure(
    InternetAddress.loopbackIPv4,
    0,
    SecurityContext()
      ..useCertificateChain(_certificate)
      ..usePrivateKey(_key),
  );
  server.listen((request) async {
    request.response
      ..statusCode = 200
      ..write('ok');
    await request.response.close();
  });
  return server;
}

Future<int> _get(HttpClient client, int port) async {
  final response = await (await client.getUrl(
    Uri.parse('https://127.0.0.1:$port/'),
  )).close();
  await response.drain<void>();
  return response.statusCode;
}

void main() {
  // The test binding answers every request itself (400); a server here is
  // asked for real.
  setUpAll(() => HttpOverrides.global = null);

  test('a certificate is each block of PEM, however the lines end', () {
    const one = '-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----';
    const two =
        '-----BEGIN CERTIFICATE-----\r\nMIIB\r\n'
        '-----END CERTIFICATE-----';
    expect(pemCertificates(one), [one]);
    expect(pemCertificates('$two\n\n$one\n'), [two, one]);
    expect(pemCertificates(''), isEmpty);
    expect(pemCertificates('not a certificate'), isEmpty);
  });

  test('a bundle with bytes that are not text still gives its PEM', () async {
    final dir = await Directory.systemTemp.createTemp('baocode-certs');
    addTearDown(() => dir.delete(recursive: true));
    final ca = File(_ca).readAsStringSync().trim();
    // A certificate appended as DER between two in PEM (#1116).
    final bundle = File('${dir.path}/ca-certificates.crt')
      ..writeAsBytesSync([
        ...ca.codeUnits,
        10,
        0x30, 0x82, 0x01, 0xb4, 0x82, 0x01, 0x59, 0x02, 0x01, 0x01, 0xff, //
        10,
        ...ca.codeUnits,
        10,
      ]);
    expect(pemCertificates(await readCertificateFile(bundle.path)), [ca, ca]);
  });

  test('what a failed handshake was is told, not only that it failed', () {
    final error = HandshakeException(
      'Handshake error in client',
      OSError(
        '\n\tCERTIFICATE_VERIFY_FAILED: unable to get local issuer '
        'certificate(handshake.cc:392)',
      ),
    );
    expect(
      handshakeFailure(error),
      'CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate',
    );
    expect(
      handshakeFailure(const HandshakeException('Handshake error in client')),
      'Handshake error in client',
    );
  });

  test('a root the bundled ones lack is trusted once the machine\'s are '
      'added', () async {
    final server = await _serve();
    addTearDown(() => server.close(force: true));

    final bundledOnly = HttpClient();
    addTearDown(bundledOnly.close);
    await expectLater(
      _get(bundledOnly, server.port),
      throwsA(isA<HandshakeException>()),
    );

    final withSystem = HttpClient(
      context: contextTrusting(await File(_ca).readAsString()),
    );
    addTearDown(withSystem.close);
    expect(await _get(withSystem, server.port), 200);
  });

  test('upstreamSecurityContext caches a single SecurityContext across '
      'concurrent callers and deduplicates/chunks system PEM roots', () async {
    addTearDown(() {
      systemCertificatesProviderForTesting = null;
      resetTlsCacheForTesting();
    });
    resetTlsCacheForTesting();
    final caPem = await File(_ca).readAsString();
    var loads = 0;
    // Duplicate the real CA plus 35 synthetic PEM blocks to exercise both
    // deduplication and multi-chunk yielding (> _certBatchSize).
    final repeated = StringBuffer()
      ..writeln(caPem)
      ..writeln(caPem);
    for (var i = 0; i < 35; i++) {
      repeated.writeln(
        '-----BEGIN CERTIFICATE-----\nINVALIDBLOCK$i\n-----END CERTIFICATE-----',
      );
    }
    systemCertificatesProviderForTesting = () async {
      loads++;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      return repeated.toString();
    };

    final contexts = await Future.wait([
      upstreamSecurityContext(),
      upstreamSecurityContext(),
      upstreamSecurityContext(),
    ]);
    expect(loads, 1);
    expect(identical(contexts[0], contexts[1]), isTrue);
    expect(identical(contexts[1], contexts[2]), isTrue);

    // Subsequent call hits cache without reloading OS certificates.
    final again = await upstreamSecurityContext();
    expect(identical(again, contexts[0]), isTrue);
    expect(loads, 1);

    // Built context trusts the custom CA loaded through the async chunked path.
    final server = await _serve();
    addTearDown(() => server.close(force: true));
    final client = HttpClient(context: contexts[0]);
    addTearDown(client.close);
    expect(await _get(client, server.port), 200);
  });
}
