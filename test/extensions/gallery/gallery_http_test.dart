import 'dart:convert';
import 'dart:io';

import 'package:baocode/extensions/gallery/gallery_http.dart';
import 'package:baocode/extensions/gallery/open_vsx_client.dart';
import 'package:baocode/network/network_proxy_io.dart';
import 'package:baocode/network/proxy_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestNotifier extends ChangeNotifier {
  void fire() => notifyListeners();
  bool get listening => hasListeners;
}

class _Proxy extends NetworkProxy {
  @override
  final _TestNotifier routeChanges = _TestNotifier();
}

void main() {
  final previousOverrides = HttpOverrides.current;
  setUpAll(() => HttpOverrides.global = null);
  tearDownAll(() => HttpOverrides.global = previousOverrides);

  test('closing the gallery releases only its own proxy listener', () {
    final previous = NetworkProxy.instance;
    addTearDown(() => NetworkProxy.instance = previous);
    final proxy = _Proxy();
    NetworkProxy.instance = proxy;
    final gallery = OpenVsxClient();
    expect(proxy.routeChanges.listening, isTrue);
    NetworkProxy.instance = previous;
    gallery.dispose();
    expect(proxy.routeChanges.listening, isFalse);

    NetworkProxy.instance = proxy;
    final shared = IoGalleryHttp();
    OpenVsxClient(http: shared).dispose();
    expect(proxy.routeChanges.listening, isTrue);
    shared.close();
    expect(proxy.routeChanges.listening, isFalse);
    proxy.routeChanges.dispose();
  });

  test(
    'IoGalleryHttp routes through NetworkProxy and resets on routeChanges',
    () async {
      final previous = NetworkProxy.instance;
      addTearDown(() => NetworkProxy.instance = previous);

      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      upstream.listen((req) {
        req.response
          ..statusCode = HttpStatus.ok
          ..write('direct:${req.uri.path}')
          ..close();
      });

      final proxyServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => proxyServer.close(force: true));
      final proxiedTargets = <String>[];
      proxyServer.listen((req) {
        proxiedTargets.add(req.uri.toString());
        req.response
          ..statusCode = HttpStatus.ok
          ..write('via-proxy:${req.uri}')
          ..close();
      });

      var mode = 'manual';
      final settingsChanges = _TestNotifier();
      addTearDown(settingsChanges.dispose);

      final proxy = NetworkProxy(
        system: () async => const ProxyRoute.direct(),
        environment: () async => const {},
      );
      proxy.follow(settingsChanges, (key) {
        if (key == ProxyMode.settingKey) return mode;
        if (key == ProxyMode.urlKey) {
          return 'http://127.0.0.1:${proxyServer.port}';
        }
        return null;
      });
      await proxy.resolve();
      NetworkProxy.instance = proxy;

      final http = IoGalleryHttp();
      addTearDown(http.close);

      // Non-loopback host goes through the configured HTTP proxy.
      final viaProxy = await http.get(
        Uri.parse('http://gallery.example/api/v1'),
      );
      expect(viaProxy.statusCode, 200);
      expect(utf8.decode(await viaProxy.bytes()), contains('via-proxy:'));
      expect(proxiedTargets, hasLength(1));

      // Switching proxy off notifies routeChanges and subsequent requests bypass proxy.
      mode = 'off';
      settingsChanges.fire();
      await proxy.resolve();

      final direct = await http.get(
        Uri.parse('http://127.0.0.1:${upstream.port}/direct-check'),
      );
      expect(direct.statusCode, 200);
      expect(utf8.decode(await direct.bytes()), 'direct:/direct-check');
      expect(proxiedTargets, hasLength(1));
    },
  );
}
